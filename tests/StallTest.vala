// What must not hold up the panel or be done more than once, against fakepulse.c and slow stand-ins

private delegate bool Condition ();

private static void wait_for (Condition condition) {
    var deadline = get_monotonic_time () + 10 * TimeSpan.SECOND;
    while (!condition ()) {
        assert_true (get_monotonic_time () < deadline);
        if (!MainContext.default ().iteration (false)) {
            Thread.usleep (1000);
        }
    }
}

private static void settle (int milliseconds = 200) {
    var end = get_monotonic_time () + milliseconds * TimeSpan.MILLISECOND;
    wait_for (() => get_monotonic_time () > end);
}

private static string said;

private static void wait_call (string call) {
    wait_for (() => {
        said = (said ?? "") + Fake.take_calls ();
        return (call + "\n") in said;
    });
}

private static void forget_calls () {
    settle ();
    Fake.take_calls ();
    said = "";
}

private static int count (string call) {
    var found = 0;
    foreach (unowned var line in said.split ("\n")) {
        if (line == call) {
            found++;
        }
    }

    return found;
}

private static void collect (Gtk.Widget root, Type type, GenericArray<Gtk.Widget> into) {
    if (root.get_type ().is_a (type)) {
        into.add (root);
    }

    for (var child = root.get_first_child (); child != null; child = child.get_next_sibling ()) {
        collect (child, type, into);
    }
}

private static GenericArray<Gtk.Widget> all (Gtk.Widget root, Type type) {
    var found = new GenericArray<Gtk.Widget> ();
    collect (root, type, found);
    return found;
}

private const int SINK_INPUT = 2;
private const int SOURCE_OUTPUT = 3;
private const int SINK = 0;
private const int CARD = 9;
private const int NEW = 0;
private const int CHANGE = 0x10;
private const int REMOVE = 0x20;
private const string DUPLEX = "output:analog-stereo+input:analog-stereo";
private const uint SLOW_MS = 600;

private static void a_computer () {
    Fake.server ("alsa_out", "alsa_in");
    Fake.card (0, "alsa_card", "Built-in Audio", "internal", null, DUPLEX);
    Fake.port (0, "analog-output-speaker", "Speakers", false, true, 100, DUPLEX + "=65");
    Fake.port (0, "analog-output-headphones", "Headphones", false, true, 90, DUPLEX + "=65", "headphone");
    Fake.port (0, "analog-input-mic", "Microphone", true, true, 80, DUPLEX + "=65");
    Fake.sink (0, "alsa_out", 0, "analog-output-speaker", false, 50);
    Fake.source (1, "alsa_in", 0, "analog-input-mic", false, 40);
}

private static Sound.Widgets.DeviceItem? item_for (Gtk.Widget root, string port) {
    var items = all (root, typeof (Sound.Widgets.DeviceItem));
    for (int i = 0; i < items.length; i++) {
        var item = (Sound.Widgets.DeviceItem) items[i];
        if (item.device.port_name == port) {
            return item;
        }
    }

    return null;
}

private class Devices {
    public Sound.Widgets.DeviceManagerWidget output;
    public Sound.Widgets.DeviceManagerWidget input;

    public Devices () {
        a_computer ();
        output = new Sound.Widgets.DeviceManagerWidget () { direction = OUTPUT };
        input = new Sound.Widgets.DeviceManagerWidget () { direction = INPUT };
        wait_for (() => item_for (output, "analog-output-speaker") != null
                        && item_for (input, "analog-input-mic") != null);
        wait_for (() => item_for (output, "analog-output-speaker").device.is_default);
        wait_for (() => item_for (input, "analog-input-mic").device.is_default);
        settle ();
    }
}

private static void pam_once () {
    said = "";
    new Devices ();
    said += Fake.take_calls ();
    assert_cmpint (count ("connect-as org.wingpanel.indicator.sound"), EQ, 1);
}

// The index of a stream is not the index of a device
private static void stream_removal () {
    var devices = new Devices ();
    var speakers = item_for (devices.output, "analog-output-speaker").device;
    var microphone = item_for (devices.input, "analog-input-mic").device;
    Fake.event (SINK_INPUT, REMOVE, 0);
    Fake.event (SOURCE_OUTPUT, REMOVE, 1);
    settle ();
    assert_cmpstr (speakers.sink_name, EQ, "alsa_out");
    assert_cmpstr (microphone.source_name, EQ, "alsa_in");
}

private static void defaulted_once () {
    var devices = new Devices ();
    var headphones = item_for (devices.output, "analog-output-headphones").device;
    var times = 0;
    headphones.defaulted.connect (() => times++);
    Fake.sink (0, "alsa_out", 0, "analog-output-headphones", false, 50);
    Fake.event (SINK, CHANGE, 0);
    wait_for (() => headphones.is_default);
    settle ();
    assert_cmpint (times, EQ, 1);
}

private static void device_freed () {
    var devices = new Devices ();
    Fake.card (1, "usb_card", "Speaker", "speaker", null, DUPLEX);
    Fake.port (1, "usb-output", "USB", false, true, 40, DUPLEX + "=65");
    Fake.event (CARD, NEW, 1);
    wait_for (() => item_for (devices.output, "usb-output") != null);
    var freed = false;
    item_for (devices.output, "usb-output").device.weak_ref (() => { freed = true; });
    Fake.event (CARD, REMOVE, 1);
    wait_for (() => item_for (devices.output, "usb-output") == null);
    settle ();
    assert_true (freed);
}

private static void streams_coalesced () {
    var streams = Sound.Services.AppStreams.get_default ();
    settle ();
    var times = 0;
    streams.changed.connect (() => times++);
    for (uint32 i = 0; i < 5; i++) {
        Fake.sink_input (10 + i, "Music", "application.name=fake", 50, false);
    }
    for (uint32 i = 0; i < 5; i++) {
        Fake.event (SINK_INPUT, NEW, 10 + i);
    }
    settle ();
    assert_cmpint (times, EQ, 1);
}

[DBus (name = "org.mpris.MediaPlayer2")]
public class FakeApp : Object {
    public string identity { owned get { return "fake"; } }
}

[DBus (name = "org.mpris.MediaPlayer2.Player")]
public class FakePlayer : Object {
    public string playback_status { owned get { return "Playing"; } }
    public HashTable<string, Variant> metadata {
        owned get { return new HashTable<string, Variant> (str_hash, str_equal); }
    }
}

// Has nothing but a status, as much as some players offer
[DBus (name = "org.mpris.MediaPlayer2.Player")]
public class BarePlayer : Object {
    public string playback_status { owned get { return "Playing"; } }
}

[DBus (name = "org.gnome.Shell")]
public class FakeShell : Object {
    [DBus (visible = false)]
    public uint delay_ms = 0;
    [DBus (visible = false)]
    public AsyncQueue<string> calls = new AsyncQueue<string> ();
    private uint last = 0;

    public signal void accelerator_activated (uint action, HashTable<string, Variant> parameters);

    public uint[] grab_accelerators (Sound.Accelerator[] accelerators) throws DBusError, IOError {
        Thread.usleep (delay_ms * 1000);
        uint[] ids = {};
        var names = "grab";
        foreach (var accelerator in accelerators) {
            ids += ++last;
            names += " " + accelerator.name;
        }
        calls.push (names);
        return ids;
    }

    public bool ungrab_accelerators (uint[] actions) throws DBusError, IOError {
        Thread.usleep (delay_ms * 1000);
        calls.push ("ungrab %d".printf (actions.length));
        return true;
    }
}

[DBus (name = "org.freedesktop.Notifications")]
public class FakeNotifications : Object {
    [DBus (visible = false)]
    public uint delay_ms = 0;
    [DBus (visible = false)]
    public AsyncQueue<string> calls = new AsyncQueue<string> ();

    public string[] get_capabilities () throws DBusError, IOError {
        return { "body" };
    }

    public void get_server_information (out string name, out string vendor, out string version,
                                        out string spec_version) throws DBusError, IOError {
        name = "fake";
        vendor = "fake";
        version = "1";
        spec_version = "1.2";
    }

    public uint32 notify (string app_name, uint32 replaces_id, string app_icon, string summary, string body,
                          string[] actions, HashTable<string, Variant> hints, int timeout) throws DBusError, IOError {
        Thread.usleep (delay_ms * 1000);
        calls.push ("notify %u %d".printf (replaces_id, hints["value"].get_int32 ()));
        return 7;
    }

    public void close_notification (uint32 id) throws DBusError, IOError {
        Thread.usleep (delay_ms * 1000);
        calls.push ("close %u".printf (id));
    }
}

private delegate void Register (DBusConnection connection) throws Error;

private class Service {
    private MainContext context = new MainContext ();
    private MainLoop loop;
    private DBusConnection connection;
    private Thread<void> thread;

    public Service (string name, Register register) {
        loop = new MainLoop (context);
        var ready = new AsyncQueue<string> ();
        thread = new Thread<void> ("service", () => {
            context.push_thread_default ();
            try {
                connection = new DBusConnection.for_address_sync (
                    BusType.SESSION.get_address_sync (),
                    DBusConnectionFlags.AUTHENTICATION_CLIENT | DBusConnectionFlags.MESSAGE_BUS_CONNECTION);
                register (connection);
                connection.call_sync (
                    "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "RequestName",
                    new Variant ("(su)", name, 0), null, DBusCallFlags.NONE, -1);
            } catch (Error e) {
                error (e.message);
            }
            ready.push ("ready");
            loop.run ();
            context.pop_thread_default ();
        });
        ready.pop ();
    }
}

private static string next_call (AsyncQueue<string> calls) {
    string? call = null;
    wait_for (() => (call = calls.try_pop ()) != null);
    return call;
}

private static void closed_rows () {
    var app = new FakeApp ();
    var player = new FakePlayer ();
    new Service ("org.mpris.MediaPlayer2.fake", (connection) => {
        connection.register_object ("/org/mpris/MediaPlayer2", app);
        connection.register_object ("/org/mpris/MediaPlayer2", player);
    });
    var list = new Sound.Widgets.PlayerList ();
    wait_for (() => all (list, typeof (Sound.Widgets.PlayerRow)).length == 1);
    var row = (Sound.Widgets.PlayerRow) all (list, typeof (Sound.Widgets.PlayerRow))[0];
    var volume = (Sound.Widgets.Scale) all (row, typeof (Sound.Widgets.Scale))[0];
    settle ();
    Fake.sink_input (10, "Music", "application.name=fake", 50, false);
    Fake.event (SINK_INPUT, NEW, 10);
    settle ();
    // Nothing is worked out for a menu that is closed
    assert_false (volume.visible);
    var window = new Gtk.Window () { child = list };
    window.present ();
    wait_for (() => volume.visible);
}

private static void bare_player () {
    var app = new FakeApp ();
    var player = new BarePlayer ();
    new Service ("org.mpris.MediaPlayer2.bare", (connection) => {
        connection.register_object ("/org/mpris/MediaPlayer2", app);
        connection.register_object ("/org/mpris/MediaPlayer2", player);
    });
    var list = new Sound.Widgets.PlayerList ();
    wait_for (() => all (list, typeof (Sound.Widgets.PlayerRow)).length == 1);
    settle ();
}

private class World {
    public FakeShell shell = new FakeShell ();
    public FakeNotifications notifications = new FakeNotifications ();
    public Sound.Indicator indicator;

    public World (uint shell_delay = 0) {
        shell.delay_ms = shell_delay;
        new Service ("org.gnome.Shell", (connection) => {
            connection.register_object ("/org/gnome/Shell", shell);
        });
        new Service ("org.freedesktop.Notifications", (connection) => {
            connection.register_object ("/org/freedesktop/Notifications", notifications);
        });
        a_computer ();
        indicator = new Sound.Indicator (true);
    }

    public void press (uint action) {
        shell.accelerator_activated (action, new HashTable<string, Variant> (str_hash, str_equal));
    }
}

private static void notifications () {
    var world = new World ();
    next_call (world.shell.calls);
    settle (1200);
    world.notifications.delay_ms = SLOW_MS;

    var stall = new Test.Stall ();
    world.press (1);
    assert_true (stall.finish (100) < Test.Stall.LIMIT_MS);

    // A press while the server has not answered yet replaces the same notification, with the newest value
    world.press (1);
    assert_cmpstr (next_call (world.notifications.calls), EQ, "notify 0 56");
    assert_cmpstr (next_call (world.notifications.calls), EQ, "notify 7 62");

    stall = new Test.Stall ();
    world.indicator.get_widget ();
    world.indicator.opened ();
    assert_true (stall.finish (100) < Test.Stall.LIMIT_MS);
    assert_cmpstr (next_call (world.notifications.calls), EQ, "close 7");
}

/* A volume notification on its way to being closed, with the server slow to answer */
private static Sound.Services.OsdNotification closing (FakeNotifications server) {
    server.delay_ms = 300;
    new Service ("org.freedesktop.Notifications", (connection) => {
        connection.register_object ("/org/freedesktop/Notifications", server);
    });
    var notification = new Sound.Services.OsdNotification ();
    notification.show ("icon", 1);
    notification.close ();
    assert_cmpstr (next_call (server.calls), EQ, "notify 0 1");
    // The answer is in and the request to close is not answered yet
    settle (100);
    return notification;
}

// Asking again while it is closing does not close the next one
private static void closed_twice () {
    var server = new FakeNotifications ();
    var notification = closing (server);
    notification.close ();
    assert_cmpstr (next_call (server.calls), EQ, "close 7");
    settle (500);
    notification.show ("icon", 2);
    assert_cmpstr (next_call (server.calls), EQ, "notify 0 2");
    settle (800);
    assert_null (server.calls.try_pop ());
}

private static void grabs () {
    var stall = new Test.Stall ();
    var world = new World (SLOW_MS);
    assert_true (stall.finish (100) < Test.Stall.LIMIT_MS);
    next_call (world.shell.calls);
    settle ();

    stall = new Test.Stall ();
    Sound.Indicator.settings.set_strv ("volume-mute", { "<Super>m" });
    assert_true (stall.finish (100) < Test.Stall.LIMIT_MS);
    assert_cmpstr (next_call (world.shell.calls), EQ, "ungrab 5");
    assert_true (next_call (world.shell.calls).has_suffix (" <Super>m"));
}

// Keys changed again while the shell is still answering: the last ones are grabbed, and a press counts once
private static void grab_race () {
    var world = new World (200);
    // The first grab is on its way
    settle (50);
    Sound.Indicator.settings.set_strv ("volume-mute", { "<Super>m" });
    Sound.Indicator.settings.set_strv ("volume-mute", { "<Super>n" });
    var last = "";
    var grabbed = 0;
    var released = 0;
    wait_for (() => {
        var call = world.shell.calls.try_pop ();
        if (call != null) {
            last = call;
            if (call.has_prefix ("ungrab ")) {
                released += int.parse (call.substring (7));
            } else {
                grabbed += call.split (" ").length - 1;
            }
        }

        return call == null && last.has_suffix (" <Super>n");
    });
    settle (1500);
    var call = world.shell.calls.try_pop ();
    while (call != null) {
        if (call.has_prefix ("ungrab ")) {
            released += int.parse (call.substring (7));
        } else {
            grabbed += call.split (" ").length - 1;
        }
        call = world.shell.calls.try_pop ();
    }
    // Only the latest set is still held
    assert_cmpint (grabbed - released, EQ, 5);

    forget_calls ();
    // The volume up key of the latest grab
    world.press (grabbed - 4);
    wait_call ("sink-volume #0 56");
    settle ();
    said += Fake.take_calls ();
    assert_false ("sink-volume #0 62" in said);
}

private static void sounds () {
    Fake.sound_delay ((int) SLOW_MS);
    var stall = new Test.Stall ();
    var world = new World ();
    assert_true (stall.finish (100) < Test.Stall.LIMIT_MS);
    next_call (world.shell.calls);
    settle (1200);
    world.indicator.get_widget ();
    world.indicator.opened ();
    said = "";

    stall = new Test.Stall ();
    world.press (1);
    assert_true (stall.finish (200) < Test.Stall.LIMIT_MS);
    wait_call ("play audio-volume-change");
}

public static int main (string[] args) {
    if (!PrivateBus.up ()) {
        return 77;
    }
    if (!Gtk.init_check ()) {
        return 77;
    }
    GLib.Test.init (ref args);
    Log.set_always_fatal (LogLevelFlags.LEVEL_ERROR | LogLevelFlags.LEVEL_CRITICAL);
    Granite.init ();
    var indicator_class = typeof (Sound.Indicator).class_ref ();
    assert_nonnull (indicator_class);
    GLib.Test.add_func ("/stall/pam-once", pam_once);
    GLib.Test.add_func ("/stall/stream-removal", stream_removal);
    GLib.Test.add_func ("/stall/defaulted-once", defaulted_once);
    GLib.Test.add_func ("/stall/device-freed", device_freed);
    GLib.Test.add_func ("/stall/streams-coalesced", streams_coalesced);
    GLib.Test.add_func ("/stall/closed-rows", closed_rows);
    GLib.Test.add_func ("/stall/bare-player", bare_player);
    GLib.Test.add_func ("/stall/notifications", notifications);
    GLib.Test.add_func ("/stall/closed-twice", closed_twice);
    GLib.Test.add_func ("/stall/grabs", grabs);
    GLib.Test.add_func ("/stall/grab-race", grab_race);
    GLib.Test.add_func ("/stall/sounds", sounds);
    return GLib.Test.run ();
}
