/* A stand-in for libpulse's server connection, linked into the tests ahead of the real library: the test says which
 * cards, sinks and streams exist, and reads back what the program asked the server to do. Replies arrive from the
 * main loop, as they do from a real server. The pure helpers (volumes, channel maps, property lists) stay real. */

#define _GNU_SOURCE
#include <dlfcn.h>
#include <stdlib.h>
#include <string.h>
#include <glib.h>
#include <pulse/pulseaudio.h>
#include <pulse/ext-stream-restore.h>
#include <canberra.h>

typedef struct {
    pa_context_state_t state;
    pa_context_notify_cb_t state_cb;
    void *state_data;
    pa_context_subscribe_cb_t subscribe_cb;
    void *subscribe_data;
    pa_subscription_mask_t mask;
    gboolean dead;
} Context;

typedef struct {
    pa_operation_state_t state;
} Operation;

typedef struct {
    char *name, *description, *profiles, *form_factor, *icon;
    int input, available;
    guint32 priority;
} Port;

typedef struct {
    guint32 index;
    char *name, *description, *form_factor, *icon, *profile;
    GPtrArray *ports;
} Card;

/* Sinks and sources */
typedef struct {
    guint32 index, card, monitor_of;
    char *name, *port;
    int mute, percent, channels, state;
} Node;

typedef struct {
    guint32 index;
    char *name, *props;
    int percent, mute, channels;
} Stream_;

static GPtrArray *contexts, *cards, *sinks, *sources, *inputs, *outputs, *restores, *calls;
static char *default_sink, *default_source;
static int fail_requests;
static int hold_operations;

static void init (void) {
    if (contexts) return;
    contexts = g_ptr_array_new ();
    cards = g_ptr_array_new ();
    sinks = g_ptr_array_new ();
    sources = g_ptr_array_new ();
    inputs = g_ptr_array_new ();
    outputs = g_ptr_array_new ();
    restores = g_ptr_array_new ();
    calls = g_ptr_array_new_with_free_func (g_free);
}

/* Sounds are asked for from a thread of their own */
static GMutex calls_lock;

static void record (const char *format, ...) G_GNUC_PRINTF (1, 2);
static void record (const char *format, ...) {
    va_list args;
    init ();
    va_start (args, format);
    g_mutex_lock (&calls_lock);
    g_ptr_array_add (calls, g_strdup_vprintf (format, args));
    g_mutex_unlock (&calls_lock);
    va_end (args);
}

/* ---- what the test controls ---- */

char *fake_take_calls (void) {
    init ();
    GString *all = g_string_new (NULL);
    g_mutex_lock (&calls_lock);
    for (guint i = 0; i < calls->len; i++) {
        g_string_append (all, g_ptr_array_index (calls, i));
        g_string_append_c (all, '\n');
    }
    g_ptr_array_set_size (calls, 0);
    g_mutex_unlock (&calls_lock);
    return g_string_free (all, FALSE);
}

void fake_fail_requests (int fail) { fail_requests = fail; }
void fake_hold_operations (int hold) { hold_operations = hold; }

void fake_server (const char *sink, const char *source) {
    g_free (default_sink);
    g_free (default_source);
    default_sink = g_strdup (sink);
    default_source = g_strdup (source);
}

static Card *find_card (guint32 index) {
    init ();
    for (guint i = 0; i < cards->len; i++) {
        Card *card = g_ptr_array_index (cards, i);
        if (card->index == index) return card;
    }
    return NULL;
}

void fake_card (guint32 index, const char *name, const char *description, const char *form_factor,
                const char *icon, const char *active_profile) {
    Card *card = find_card (index);
    if (!card) {
        card = g_new0 (Card, 1);
        card->ports = g_ptr_array_new ();
        g_ptr_array_add (cards, card);
    }
    card->index = index;
    card->name = g_strdup (name);
    card->description = g_strdup (description);
    card->form_factor = g_strdup (form_factor);
    card->icon = g_strdup (icon);
    card->profile = g_strdup (active_profile);
}

/* profiles is "name=priority,name=priority" */
void fake_port (guint32 card_index, const char *name, const char *description, int input, int available,
                guint32 priority, const char *profiles, const char *form_factor, const char *icon) {
    Card *card = find_card (card_index);
    g_assert (card);
    Port *port = NULL;
    for (guint i = 0; i < card->ports->len; i++) {
        Port *p = g_ptr_array_index (card->ports, i);
        if (!strcmp (p->name, name)) port = p;
    }
    if (!port) {
        port = g_new0 (Port, 1);
        g_ptr_array_add (card->ports, port);
    }
    port->name = g_strdup (name);
    port->description = g_strdup (description);
    port->input = input;
    port->available = available;
    port->priority = priority;
    port->profiles = g_strdup (profiles);
    port->form_factor = g_strdup (form_factor);
    port->icon = g_strdup (icon);
}

static Node *find_node (GPtrArray *nodes, guint32 index, const char *name) {
    init ();
    for (guint i = 0; i < nodes->len; i++) {
        Node *node = g_ptr_array_index (nodes, i);
        if (name ? !strcmp (node->name, name) : node->index == index) return node;
    }
    return NULL;
}

static Node *put_node (GPtrArray *nodes, guint32 index, const char *name, guint32 card, const char *port, int mute,
                       int percent, int channels) {
    Node *node = find_node (nodes, index, NULL);
    if (!node) {
        node = g_new0 (Node, 1);
        g_ptr_array_add (nodes, node);
    }
    node->index = index;
    node->name = g_strdup (name);
    node->card = card;
    node->port = g_strdup (port);
    node->mute = mute;
    node->percent = percent;
    node->channels = channels;
    node->monitor_of = PA_INVALID_INDEX;
    return node;
}

void fake_sink (guint32 index, const char *name, guint32 card, const char *port, int mute, int percent, int channels,
                int running) {
    init ();
    put_node (sinks, index, name, card, port, mute, percent, channels)->state =
        running ? PA_SINK_RUNNING : PA_SINK_IDLE;
}

void fake_source (guint32 index, const char *name, guint32 card, const char *port, int mute, int percent,
                  int running, int monitor) {
    init ();
    Node *node = put_node (sources, index, name, card, port, mute, percent, 1);
    node->state = running ? PA_SOURCE_RUNNING : PA_SOURCE_IDLE;
    if (monitor) node->monitor_of = 0;
}

static Stream_ *put_stream (GPtrArray *streams, guint32 index, const char *name, const char *props) {
    init ();
    Stream_ *stream = NULL;
    for (guint i = 0; i < streams->len; i++) {
        Stream_ *s = g_ptr_array_index (streams, i);
        if (s->index == index) stream = s;
    }
    if (!stream) {
        stream = g_new0 (Stream_, 1);
        g_ptr_array_add (streams, stream);
    }
    stream->index = index;
    stream->name = g_strdup (name);
    stream->props = g_strdup (props);
    return stream;
}

/* props is "key=value;key=value" */
void fake_sink_input (guint32 index, const char *name, const char *props, int percent, int mute, int channels) {
    Stream_ *stream = put_stream (inputs, index, name, props);
    stream->percent = percent;
    stream->mute = mute;
    stream->channels = channels;
}

void fake_source_output (guint32 index, const char *props) {
    put_stream (outputs, index, "capture", props);
}

void fake_restore_entry (const char *name) {
    init ();
    g_ptr_array_add (restores, g_strdup (name));
}

static pa_volume_t volume_of (int percent) {
    return (pa_volume_t) ((double) PA_VOLUME_NORM * percent / 100.0 + 0.5);
}

static int percent_of (const pa_cvolume *volume) {
    return (int) (pa_cvolume_max (volume) * 100.0 / PA_VOLUME_NORM + 0.5);
}

static gboolean alive (Context *c) { return !c->dead; }

/* facility and type are PA_SUBSCRIPTION_EVENT_* values */
void fake_event (int facility, int type, guint32 index) {
    init ();
    for (guint i = 0; i < contexts->len; i++) {
        Context *c = g_ptr_array_index (contexts, i);
        if (alive (c) && c->subscribe_cb && (c->mask & (1 << facility))) {
            c->subscribe_cb ((pa_context *) c, facility | type, index, c->subscribe_data);
        }
    }
}

/* Every connection changes to this state, such as when the server goes away */
void fake_context_state (int state) {
    init ();
    guint count = contexts->len;
    for (guint i = 0; i < count; i++) {
        Context *c = g_ptr_array_index (contexts, i);
        if (alive (c) && c->state_cb) {
            c->state = state;
            c->state_cb ((pa_context *) c, c->state_data);
        }
    }
}

/* ---- libpulse ---- */

pa_context *pa_context_new_with_proplist (pa_mainloop_api *api, const char *name, const pa_proplist *proplist) {
    init ();
    Context *c = g_new0 (Context, 1);
    g_ptr_array_add (contexts, c);
    record ("connect-as %s", pa_proplist_gets ((pa_proplist *) proplist, PA_PROP_APPLICATION_ID));
    return (pa_context *) c;
}

pa_context *pa_context_new (pa_mainloop_api *api, const char *name) {
    init ();
    Context *c = g_new0 (Context, 1);
    g_ptr_array_add (contexts, c);
    return (pa_context *) c;
}

pa_context *pa_context_ref (pa_context *c) { return c; }
void pa_context_unref (pa_context *c) { ((Context *) c)->dead = TRUE; }
void pa_context_disconnect (pa_context *c) {
    ((Context *) c)->dead = TRUE;
    record ("disconnect");
}

static gboolean become_ready (gpointer data) {
    Context *c = data;
    if (alive (c)) {
        c->state = PA_CONTEXT_READY;
        if (c->state_cb) c->state_cb ((pa_context *) c, c->state_data);
    }
    return G_SOURCE_REMOVE;
}

int pa_context_connect (pa_context *c, const char *server, pa_context_flags_t flags, const pa_spawn_api *api) {
    g_idle_add (become_ready, c);
    return 0;
}

int pa_context_errno (const pa_context *c) { return 0; }

pa_context_state_t pa_context_get_state (const pa_context *c) { return ((const Context *) c)->state; }

void pa_context_set_state_callback (pa_context *c, pa_context_notify_cb_t cb, void *data) {
    ((Context *) c)->state_cb = cb;
    ((Context *) c)->state_data = data;
}

void pa_context_set_subscribe_callback (pa_context *c, pa_context_subscribe_cb_t cb, void *data) {
    ((Context *) c)->subscribe_cb = cb;
    ((Context *) c)->subscribe_data = data;
}

static pa_operation *operation (void) {
    Operation *o = g_new0 (Operation, 1);
    o->state = hold_operations ? PA_OPERATION_RUNNING : PA_OPERATION_DONE;
    return (pa_operation *) o;
}

pa_operation *pa_operation_ref (pa_operation *o) { return o; }
void pa_operation_unref (pa_operation *o) {}
pa_operation_state_t pa_operation_get_state (const pa_operation *o) { return ((const Operation *) o)->state; }
void pa_operation_cancel (pa_operation *o) {
    ((Operation *) o)->state = PA_OPERATION_CANCELLED;
    record ("cancel-operation");
}

pa_operation *pa_context_subscribe (pa_context *c, pa_subscription_mask_t mask, pa_context_success_cb_t cb, void *data) {
    ((Context *) c)->mask = mask;
    return operation ();
}

/* ---- replies ---- */

typedef enum { SERVER, CARDS, SINKS, SOURCES, INPUTS, OUTPUT, SUCCESS, RESTORE } Kind;

typedef struct {
    Kind kind;
    Context *context;
    void (*cb) (void);
    void *data;
    gboolean one;
    guint32 index;
    char *name;
} Reply;

static pa_proplist *proplist_from (const char *props) {
    pa_proplist *list = pa_proplist_new ();
    char **pairs = g_strsplit (props ? props : "", ";", -1);
    for (int i = 0; pairs[i]; i++) {
        char *equals = strchr (pairs[i], '=');
        if (equals) {
            *equals = 0;
            pa_proplist_sets (list, pairs[i], equals + 1);
        }
    }
    g_strfreev (pairs);
    return list;
}

static void node_volume (Node *node, pa_cvolume *volume, pa_channel_map *map) {
    pa_cvolume_set (volume, node->channels, volume_of (node->percent));
    pa_channel_map_init_extend (map, node->channels, PA_CHANNEL_MAP_ALSA);
}

static void send_card (Reply *r, Card *card) {
    pa_card_info info = { 0 };
    info.index = card->index;
    info.name = card->name;
    info.proplist = proplist_from (NULL);
    if (card->description) pa_proplist_sets (info.proplist, PA_PROP_DEVICE_DESCRIPTION, card->description);
    if (card->form_factor) pa_proplist_sets (info.proplist, PA_PROP_DEVICE_FORM_FACTOR, card->form_factor);
    if (card->icon) pa_proplist_sets (info.proplist, PA_PROP_DEVICE_ICON_NAME, card->icon);
    pa_card_profile_info2 active = { 0 };
    active.name = card->profile;
    info.active_profile2 = &active;

    guint n = card->ports->len;
    pa_card_port_info **ports = g_new0 (pa_card_port_info *, n + 1);
    for (guint i = 0; i < n; i++) {
        Port *port = g_ptr_array_index (card->ports, i);
        pa_card_port_info *p = g_new0 (pa_card_port_info, 1);
        p->name = port->name;
        p->description = port->description;
        p->priority = port->priority;
        p->available = port->available ? PA_PORT_AVAILABLE_UNKNOWN : PA_PORT_AVAILABLE_NO;
        p->direction = port->input ? PA_DIRECTION_INPUT : PA_DIRECTION_OUTPUT;
        p->proplist = proplist_from (NULL);
        if (port->form_factor) pa_proplist_sets (p->proplist, PA_PROP_DEVICE_FORM_FACTOR, port->form_factor);
        if (port->icon) pa_proplist_sets (p->proplist, PA_PROP_DEVICE_ICON_NAME, port->icon);

        char **profiles = g_strsplit (port->profiles, ",", -1);
        p->n_profiles = g_strv_length (profiles);
        p->profiles2 = g_new0 (pa_card_profile_info2 *, p->n_profiles + 1);
        for (guint j = 0; j < p->n_profiles; j++) {
            char **parts = g_strsplit (profiles[j], "=", 2);
            p->profiles2[j] = g_new0 (pa_card_profile_info2, 1);
            p->profiles2[j]->name = g_strdup (parts[0]);
            p->profiles2[j]->priority = parts[1] ? atoi (parts[1]) : 0;
            g_strfreev (parts);
        }
        g_strfreev (profiles);
        ports[i] = p;
    }
    info.ports = ports;
    info.n_ports = n;

    ((pa_card_info_cb_t) r->cb) ((pa_context *) r->context, &info, 0, r->data);
}

static void send_sink (Reply *r, Node *node) {
    pa_sink_info info = { 0 };
    pa_sink_port_info port = { 0 };
    pa_sink_port_info *ports[2] = { &port, NULL };
    info.index = node->index;
    info.name = node->name;
    info.description = node->name;
    info.card = node->card;
    info.mute = node->mute;
    info.state = node->state;
    node_volume (node, &info.volume, &info.channel_map);
    if (node->port) {
        port.name = node->port;
        port.description = node->port;
        info.ports = ports;
        info.n_ports = 1;
        info.active_port = &port;
    }
    ((pa_sink_info_cb_t) r->cb) ((pa_context *) r->context, &info, 0, r->data);
}

static void send_source (Reply *r, Node *node) {
    pa_source_info info = { 0 };
    pa_source_port_info port = { 0 };
    pa_source_port_info *ports[2] = { &port, NULL };
    info.index = node->index;
    info.name = node->name;
    info.description = node->name;
    info.card = node->card;
    info.mute = node->mute;
    info.state = node->state;
    info.monitor_of_sink = node->monitor_of;
    node_volume (node, &info.volume, &info.channel_map);
    if (node->port) {
        port.name = node->port;
        port.description = node->port;
        info.ports = ports;
        info.n_ports = 1;
        info.active_port = &port;
    }
    ((pa_source_info_cb_t) r->cb) ((pa_context *) r->context, &info, 0, r->data);
}

static void send_input (Reply *r, Stream_ *stream) {
    pa_sink_input_info info = { 0 };
    info.index = stream->index;
    info.name = stream->name;
    info.proplist = proplist_from (stream->props);
    info.mute = stream->mute;
    pa_cvolume_set (&info.volume, stream->channels, volume_of (stream->percent));
    pa_channel_map_init_extend (&info.channel_map, stream->channels, PA_CHANNEL_MAP_ALSA);
    ((pa_sink_input_info_cb_t) r->cb) ((pa_context *) r->context, &info, 0, r->data);
}

static void send_output (Reply *r, Stream_ *stream) {
    pa_source_output_info info = { 0 };
    info.index = stream->index;
    info.name = stream->name;
    info.proplist = proplist_from (stream->props);
    ((pa_source_output_info_cb_t) r->cb) ((pa_context *) r->context, &info, 0, r->data);
}

static gboolean deliver (gpointer user_data) {
    Reply *r = user_data;
    pa_context *c = (pa_context *) r->context;
    if (!alive (r->context)) return G_SOURCE_REMOVE;

    switch (r->kind) {
        case SERVER: {
            pa_server_info info = { 0 };
            info.default_sink_name = default_sink;
            info.default_source_name = default_source;
            ((pa_server_info_cb_t) r->cb) (c, &info, r->data);
            break;
        }
        case CARDS:
            for (guint i = 0; i < cards->len; i++) {
                Card *card = g_ptr_array_index (cards, i);
                if (!r->one || card->index == r->index) send_card (r, card);
            }
            ((pa_card_info_cb_t) r->cb) (c, NULL, 1, r->data);
            break;
        case SINKS:
        case SOURCES: {
            GPtrArray *nodes = r->kind == SINKS ? sinks : sources;
            for (guint i = 0; i < nodes->len; i++) {
                Node *node = g_ptr_array_index (nodes, i);
                if (r->one && (r->name ? g_strcmp0 (node->name, r->name) != 0 : node->index != r->index)) continue;
                if (r->kind == SINKS) send_sink (r, node);
                else send_source (r, node);
            }
            if (r->kind == SINKS) ((pa_sink_info_cb_t) r->cb) (c, NULL, 1, r->data);
            else ((pa_source_info_cb_t) r->cb) (c, NULL, 1, r->data);
            break;
        }
        case INPUTS:
        case OUTPUT: {
            GPtrArray *streams = r->kind == INPUTS ? inputs : outputs;
            for (guint i = 0; i < streams->len; i++) {
                Stream_ *stream = g_ptr_array_index (streams, i);
                if (r->one && stream->index != r->index) continue;
                if (r->kind == INPUTS) send_input (r, stream);
                else send_output (r, stream);
            }
            if (r->kind == INPUTS) ((pa_sink_input_info_cb_t) r->cb) (c, NULL, 1, r->data);
            else ((pa_source_output_info_cb_t) r->cb) (c, NULL, 1, r->data);
            break;
        }
        case SUCCESS:
            ((pa_context_success_cb_t) r->cb) (c, !fail_requests, r->data);
            break;
        case RESTORE:
            for (guint i = 0; i < restores->len; i++) {
                pa_ext_stream_restore_info info = { 0 };
                info.name = g_ptr_array_index (restores, i);
                pa_channel_map_init_stereo (&info.channel_map);
                pa_cvolume_set (&info.volume, 2, PA_VOLUME_NORM);
                info.device = "somewhere-else";
                ((pa_ext_stream_restore_read_cb_t) r->cb) (c, &info, 0, r->data);
            }
            ((pa_ext_stream_restore_read_cb_t) r->cb) (c, NULL, 1, r->data);
            break;
    }
    return G_SOURCE_REMOVE;
}

static pa_operation *reply (Kind kind, pa_context *c, void (*cb) (void), void *data, gboolean one, guint32 index,
                            const char *name) {
    Reply *r = g_new0 (Reply, 1);
    r->kind = kind;
    r->context = (Context *) c;
    r->cb = cb;
    r->data = data;
    r->one = one;
    r->index = index;
    r->name = g_strdup (name);
    g_idle_add (deliver, r);
    return operation ();
}

static pa_operation *done (pa_context *c, pa_context_success_cb_t cb, void *data) {
    if (cb) return reply (SUCCESS, c, (void (*) (void)) cb, data, FALSE, 0, NULL);
    return operation ();
}

#define CB(f) ((void (*) (void)) (f))

pa_operation *pa_context_get_server_info (pa_context *c, pa_server_info_cb_t cb, void *data) {
    return reply (SERVER, c, CB (cb), data, FALSE, 0, NULL);
}
pa_operation *pa_context_get_card_info_list (pa_context *c, pa_card_info_cb_t cb, void *data) {
    return reply (CARDS, c, CB (cb), data, FALSE, 0, NULL);
}
pa_operation *pa_context_get_card_info_by_index (pa_context *c, uint32_t index, pa_card_info_cb_t cb, void *data) {
    return reply (CARDS, c, CB (cb), data, TRUE, index, NULL);
}
pa_operation *pa_context_get_sink_info_list (pa_context *c, pa_sink_info_cb_t cb, void *data) {
    return reply (SINKS, c, CB (cb), data, FALSE, 0, NULL);
}
pa_operation *pa_context_get_sink_info_by_index (pa_context *c, uint32_t index, pa_sink_info_cb_t cb, void *data) {
    return reply (SINKS, c, CB (cb), data, TRUE, index, NULL);
}
pa_operation *pa_context_get_sink_info_by_name (pa_context *c, const char *name, pa_sink_info_cb_t cb, void *data) {
    return reply (SINKS, c, CB (cb), data, TRUE, 0, name);
}
pa_operation *pa_context_get_source_info_list (pa_context *c, pa_source_info_cb_t cb, void *data) {
    return reply (SOURCES, c, CB (cb), data, FALSE, 0, NULL);
}
pa_operation *pa_context_get_source_info_by_index (pa_context *c, uint32_t index, pa_source_info_cb_t cb, void *data) {
    return reply (SOURCES, c, CB (cb), data, TRUE, index, NULL);
}
pa_operation *pa_context_get_source_info_by_name (pa_context *c, const char *name, pa_source_info_cb_t cb, void *data) {
    return reply (SOURCES, c, CB (cb), data, TRUE, 0, name);
}
pa_operation *pa_context_get_sink_input_info_list (pa_context *c, pa_sink_input_info_cb_t cb, void *data) {
    return reply (INPUTS, c, CB (cb), data, FALSE, 0, NULL);
}
pa_operation *pa_context_get_sink_input_info (pa_context *c, uint32_t index, pa_sink_input_info_cb_t cb, void *data) {
    return reply (INPUTS, c, CB (cb), data, TRUE, index, NULL);
}
pa_operation *pa_context_get_source_output_info (pa_context *c, uint32_t index, pa_source_output_info_cb_t cb,
                                                 void *data) {
    return reply (OUTPUT, c, CB (cb), data, TRUE, index, NULL);
}

/* ---- requests ---- */

pa_operation *pa_context_set_default_sink (pa_context *c, const char *name, pa_context_success_cb_t cb, void *data) {
    record ("default-sink %s", name);
    return done (c, cb, data);
}
pa_operation *pa_context_set_default_source (pa_context *c, const char *name, pa_context_success_cb_t cb, void *data) {
    record ("default-source %s", name);
    return done (c, cb, data);
}
pa_operation *pa_context_set_card_profile_by_index (pa_context *c, uint32_t index, const char *profile,
                                                    pa_context_success_cb_t cb, void *data) {
    record ("card-profile %u %s", index, profile);
    return done (c, cb, data);
}
pa_operation *pa_context_set_sink_port_by_name (pa_context *c, const char *name, const char *port,
                                                pa_context_success_cb_t cb, void *data) {
    record ("sink-port %s %s", name, port);
    return done (c, cb, data);
}
pa_operation *pa_context_set_source_port_by_name (pa_context *c, const char *name, const char *port,
                                                  pa_context_success_cb_t cb, void *data) {
    record ("source-port %s %s", name, port);
    return done (c, cb, data);
}
pa_operation *pa_context_set_sink_mute_by_name (pa_context *c, const char *name, int mute, pa_context_success_cb_t cb,
                                                void *data) {
    record ("sink-mute %s %d", name, mute);
    return done (c, cb, data);
}
pa_operation *pa_context_set_source_mute_by_name (pa_context *c, const char *name, int mute,
                                                  pa_context_success_cb_t cb, void *data) {
    record ("source-mute %s %d", name, mute);
    return done (c, cb, data);
}
pa_operation *pa_context_set_sink_mute_by_index (pa_context *c, uint32_t index, int mute, pa_context_success_cb_t cb,
                                                 void *data) {
    record ("sink-mute #%u %d", index, mute);
    return done (c, cb, data);
}
pa_operation *pa_context_set_source_mute_by_index (pa_context *c, uint32_t index, int mute,
                                                   pa_context_success_cb_t cb, void *data) {
    record ("source-mute #%u %d", index, mute);
    return done (c, cb, data);
}
pa_operation *pa_context_set_sink_volume_by_name (pa_context *c, const char *name, const pa_cvolume *volume,
                                                  pa_context_success_cb_t cb, void *data) {
    record ("sink-volume %s %d", name, percent_of (volume));
    return done (c, cb, data);
}
pa_operation *pa_context_set_source_volume_by_name (pa_context *c, const char *name, const pa_cvolume *volume,
                                                    pa_context_success_cb_t cb, void *data) {
    record ("source-volume %s %d", name, percent_of (volume));
    return done (c, cb, data);
}
pa_operation *pa_context_set_sink_volume_by_index (pa_context *c, uint32_t index, const pa_cvolume *volume,
                                                   pa_context_success_cb_t cb, void *data) {
    record ("sink-volume #%u %d", index, percent_of (volume));
    return done (c, cb, data);
}
pa_operation *pa_context_set_sink_input_volume (pa_context *c, uint32_t index, const pa_cvolume *volume,
                                                pa_context_success_cb_t cb, void *data) {
    record ("app-volume %u %d", index, (int) (pa_sw_volume_to_linear (pa_cvolume_max (volume)) * 100 + 0.5));
    return done (c, cb, data);
}
pa_operation *pa_context_set_sink_input_mute (pa_context *c, uint32_t index, int mute, pa_context_success_cb_t cb,
                                              void *data) {
    record ("app-mute %u %d", index, mute);
    return done (c, cb, data);
}

pa_operation *pa_ext_stream_restore_read (pa_context *c, pa_ext_stream_restore_read_cb_t cb, void *data) {
    return reply (RESTORE, c, CB (cb), data, FALSE, 0, NULL);
}
pa_operation *pa_ext_stream_restore_write (pa_context *c, pa_update_mode_t mode,
                                           const pa_ext_stream_restore_info info[], unsigned n, int apply,
                                           pa_context_success_cb_t cb, void *data) {
    for (unsigned i = 0; i < n; i++) record ("restore %s %s", info[i].name, info[i].device);
    return done (c, cb, data);
}

/* ---- the recording stream behind the input level meter ---- */

typedef struct {
    pa_stream_request_cb_t read_cb;
    void *read_data;
    pa_stream_notify_cb_t suspended_cb;
    void *suspended_data;
    gboolean connected;
} Recording;

static Recording *recording;
static float level;
static int level_mode; /* 0 a sample, 1 a hole, 2 a failed read */

pa_stream *pa_stream_new_with_proplist (pa_context *c, const char *name, const pa_sample_spec *ss,
                                        const pa_channel_map *map, pa_proplist *p) {
    return (pa_stream *) g_new0 (Recording, 1);
}
void pa_stream_unref (pa_stream *s) {
    if ((Recording *) s == recording) recording = NULL;
}
void pa_stream_set_read_callback (pa_stream *s, pa_stream_request_cb_t cb, void *data) {
    ((Recording *) s)->read_cb = cb;
    ((Recording *) s)->read_data = data;
}
void pa_stream_set_suspended_callback (pa_stream *s, pa_stream_notify_cb_t cb, void *data) {
    ((Recording *) s)->suspended_cb = cb;
    ((Recording *) s)->suspended_data = data;
}
int pa_stream_connect_record (pa_stream *s, const char *dev, const pa_buffer_attr *attr, pa_stream_flags_t flags) {
    recording = (Recording *) s;
    recording->connected = TRUE;
    record ("record %s", dev);
    return 0;
}
int pa_stream_disconnect (pa_stream *s) {
    ((Recording *) s)->connected = FALSE;
    record ("record-stop");
    return 0;
}
int pa_stream_peek (pa_stream *s, const void **data, size_t *nbytes) {
    if (level_mode == 2) return -1;
    *data = level_mode == 1 ? NULL : &level;
    *nbytes = sizeof (float);
    return 0;
}
int pa_stream_drop (pa_stream *s) { return 0; }

void fake_record_level (float value, int mode) {
    g_assert (recording && recording->connected);
    level = value;
    level_mode = mode;
    recording->read_cb ((pa_stream *) recording, sizeof (float), recording->read_data);
}
void fake_record_suspend (void) {
    g_assert (recording && recording->connected);
    recording->suspended_cb ((pa_stream *) recording, recording->suspended_data);
}

/* ---- event sounds: what was asked to play, finished when the test says so ---- */

static GHashTable *sound_props;
static ca_finish_callback_t sound_finished;
static void *sound_finished_data;
static ca_context *sound_context;

int ca_proplist_sets (ca_proplist *p, const char *key, const char *value) {
    static int (*real) (ca_proplist *, const char *, const char *);
    if (!real) real = (int (*) (ca_proplist *, const char *, const char *)) dlsym (RTLD_NEXT, "ca_proplist_sets");
    if (!sound_props) sound_props = g_hash_table_new_full (g_str_hash, g_str_equal, g_free, g_free);
    g_hash_table_insert (sound_props, g_strdup (key), g_strdup (value));
    return real (p, key, value);
}

/* How long the sound server takes to answer canberra, which waits for it */
static int sound_delay_ms;
void fake_sound_delay (int ms) { g_atomic_int_set (&sound_delay_ms, ms); }

int ca_context_open (ca_context *c) {
    static int (*real) (ca_context *);
    if (!real) real = (int (*) (ca_context *)) dlsym (RTLD_NEXT, "ca_context_open");
    g_usleep (g_atomic_int_get (&sound_delay_ms) * 1000);
    return real (c);
}

int ca_context_play_full (ca_context *c, uint32_t id, ca_proplist *p, ca_finish_callback_t cb, void *data) {
    g_usleep (g_atomic_int_get (&sound_delay_ms) * 1000);
    record ("play %s", (char *) g_hash_table_lookup (sound_props, CA_PROP_EVENT_ID));
    sound_context = c;
    sound_finished = cb;
    sound_finished_data = data;
    return CA_SUCCESS;
}

void fake_finish_sound (void) {
    g_assert (sound_finished);
    sound_finished (sound_context, 1, CA_SUCCESS, sound_finished_data);
    sound_finished = NULL;
}
