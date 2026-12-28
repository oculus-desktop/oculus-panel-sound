// The indicator against a stand-in sound server (fakepulse.c) and stand-ins for the shell, notifications and BlueZ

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

private static void settle (int milliseconds = 150) {
    var end = get_monotonic_time () + milliseconds * TimeSpan.MILLISECOND;
    while (get_monotonic_time () < end) {
        if (!MainContext.default ().iteration (false)) {
            Thread.usleep (1000);
        }
    }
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

private static T nth<T> (Gtk.Widget root, int index = 0) {
    var found = all (root, typeof (T));
    assert_true (index < found.length);
    return (T) found[index];
}

private static bool shows (Gtk.Widget root, string text) {
    var labels = all (root, typeof (Gtk.Label));
    for (int i = 0; i < labels.length; i++) {
        if (((Gtk.Label) labels[i]).label == text) {
            return true;
        }
    }

    return false;
}

/* ---- stand-ins that answer on their own thread, as the indicator calls them synchronously ---- */

[DBus (name = "org.gnome.Shell")]
public class FakeShell : Object {
    [DBus (visible = false)]
    public AsyncQueue<string> calls = new AsyncQueue<string> ();
    private uint last = 0;

    public signal void accelerator_activated (uint action, HashTable<string, Variant> parameters);

    public uint[] grab_accelerators (Sound.Accelerator[] accelerators) throws DBusError, IOError {
        uint[] ids = {};
        foreach (var accelerator in accelerators) {
            ids += ++last;
            calls.push ("grab %s %u".printf (accelerator.name, last));
        }
        return ids;
    }

    public bool ungrab_accelerators (uint[] actions) throws DBusError, IOError {
        calls.push ("ungrab %d".printf (actions.length));
        return true;
    }
}

[DBus (name = "org.freedesktop.Notifications")]
public class FakeNotifications : Object {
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
        calls.push ("%s %d".printf (summary, hints["value"].get_int32 ()));
        return 1;
    }

    public void close_notification (uint32 id) throws DBusError, IOError {
        calls.push ("close");
    }
}

[DBus (name = "org.freedesktop.DBus.ObjectManager")]
public class FakeBlueZ : Object {
    [DBus (visible = false)]
    public string title = "Road Song";

    public signal void interfaces_added (ObjectPath path,
                                         HashTable<string, HashTable<string, Variant>> interfaces);
    public signal void interfaces_removed (ObjectPath path, string[] interfaces);

    public HashTable<ObjectPath, HashTable<string, HashTable<string, Variant>>> get_managed_objects ()
        throws DBusError, IOError {
        return new HashTable<ObjectPath, HashTable<string, HashTable<string, Variant>>> (str_hash, str_equal);
    }
}

[DBus (name = "org.bluez.MediaPlayer1")]
public class FakeBlueZPlayer : Object {
    [DBus (visible = false)]
    public AsyncQueue<string> calls = new AsyncQueue<string> ();

    public void play () throws DBusError, IOError { calls.push ("Play"); }
    public void pause () throws DBusError, IOError { calls.push ("Pause"); }
    public void next () throws DBusError, IOError { calls.push ("Next"); }
    public void previous () throws DBusError, IOError { calls.push ("Previous"); }
}

[DBus (name = "org.mpris.MediaPlayer2")]
public class FakeApp : Object {
    public string identity { owned get { return "Fake Player"; } }
    public string desktop_entry { owned get { return "fake-player"; } }
}

[DBus (name = "org.mpris.MediaPlayer2.Player")]
public class FakePlayer : Object {
    [DBus (visible = false)]
    public AsyncQueue<string> calls = new AsyncQueue<string> ();

    public string playback_status { owned get { return "Playing"; } }
    public HashTable<string, Variant> metadata {
        owned get { return new HashTable<string, Variant> (str_hash, str_equal); }
    }

    public void pause () throws DBusError, IOError { calls.push ("Pause"); }
    public void play_pause () throws DBusError, IOError { calls.push ("PlayPause"); }
}

private delegate void Register (DBusConnection connection) throws Error;

private class Service {
    private MainContext context = new MainContext ();
    private MainLoop loop;
    public DBusConnection connection;
    private Thread<void> thread;

    public Service (string name, Register register) {
        loop = new MainLoop (context);
        var ready = new AsyncQueue<string> ();
        thread = new Thread<void> ("service", () => {
            context.push_thread_default ();
            try {
                connection = new DBusConnection.for_address_sync (
                    BusType.SESSION.get_address_sync (),
                    DBusConnectionFlags.AUTHENTICATION_CLIENT | DBusConnectionFlags.MESSAGE_BUS_CONNECTION
                );
                register (connection);
                connection.call_sync (
                    "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "RequestName",
                    new Variant ("(su)", name, 0), null, DBusCallFlags.NONE, -1
                );
            } catch (Error e) {
                error (e.message);
            }
            ready.push ("ready");
            loop.run ();
            context.pop_thread_default ();
        });
        ready.pop ();
    }

    public void emit (string path, string iface, string signal_name, Variant parameters) {
        try {
            connection.emit_signal (null, path, iface, signal_name, parameters);
        } catch (Error e) {
            error (e.message);
        }
    }

    public void quit () {
        try {
            connection.close_sync ();
        } catch (Error e) {
            error (e.message);
        }
        loop.quit ();
        thread.join ();
    }
}

private static string next_call (AsyncQueue<string> calls) {
    string? call = null;
    wait_for (() => (call = calls.try_pop ()) != null);
    return call;
}

/* ---- the scenario ---- */

private const int SINK = 0;
private const int SOURCE = 1;
private const int SERVER = 7;
private const int CARD = 9;
private const int NEW = 0;
private const int CHANGE = 0x10;
private const int REMOVE = 0x20;
private const string DUPLEX = "output:analog-stereo+input:analog-stereo";

private static void a_computer () {
    Fake.server ("alsa_out", "alsa_in");
    Fake.card (0, "alsa_card", "Built-in Audio", "internal", null, DUPLEX);
    Fake.port (0, "analog-output-speaker", "Speakers", false, true, 100, DUPLEX + "=65");
    Fake.port (0, "analog-output-headphones", "Headphones", false, true, 90, DUPLEX + "=65", "headphone");
    Fake.port (0, "analog-input-mic", "Microphone", true, true, 80, DUPLEX + "=65");
    Fake.port (0, "analog-output", "Line Out", false, true, 1, DUPLEX + "=65");
    Fake.port (0, "hdmi-output-0", "HDMI", false, false, 500, "output:hdmi-stereo=5");
    Fake.sink (0, "alsa_out", 0, "analog-output-speaker", false, 50);
    Fake.source (1, "alsa_in", 0, "analog-input-mic", false, 40);
    Fake.source (2, "alsa_out.monitor", 0, null, false, 100, false, true);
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

private static bool tooltip_says (Gtk.Widget widget, string text) {
    return widget.tooltip_markup != null && text in widget.tooltip_markup;
}

private static void indicator () {
    var shell = new FakeShell ();
    var shell_service = new Service ("org.gnome.Shell", (connection) => {
        connection.register_object ("/org/gnome/Shell", shell);
    });
    var notifications = new FakeNotifications ();
    var notification_service = new Service ("org.freedesktop.Notifications", (connection) => {
        connection.register_object ("/org/freedesktop/Notifications", notifications);
    });
    var bluez = new FakeBlueZ ();
    var bluetooth = new FakeBlueZPlayer ();
    var bluez_service = new Service ("org.bluez", (connection) => {
        connection.register_object ("/", bluez);
        connection.register_object ("/org/bluez/hci0/dev_1/player0", bluetooth);
    });
    var music = new FakePlayer ();
    var music_app = new FakeApp ();
    var music_service = new Service ("org.mpris.MediaPlayer2.fake", (connection) => {
        connection.register_object ("/org/mpris/MediaPlayer2", music_app);
        connection.register_object ("/org/mpris/MediaPlayer2", music);
    });

    a_computer ();
    var indicator = new Sound.Indicator (true);
    var display = indicator.get_display_widget ();
    var popover = indicator.get_widget ();
    assert_true (indicator.get_widget () == popover);
    var panel_box = new Gtk.Box (VERTICAL, 0);
    panel_box.append (display);
    panel_box.append (popover);
    var window = new Gtk.Window () { child = panel_box };
    window.present ();

    // The volume keys are asked of the shell
    string[] grabbed = {};
    for (int i = 0; i < 5; i++) {
        grabbed += next_call (shell.calls);
    }
    assert_cmpstr (grabbed[0], EQ, "grab XF86AudioRaiseVolume 1");
    assert_cmpstr (grabbed[4], EQ, "grab XF86AudioMute 5");

    // Players have sliders of their own
    Sound.Widgets.Scale[] sliders = {};
    var found = all (popover, typeof (Sound.Widgets.Scale));
    for (int i = 0; i < found.length; i++) {
        if (found[i].get_ancestor (typeof (Sound.Widgets.PlayerRow)) == null) {
            sliders += (Sound.Widgets.Scale) found[i];
        }
    }
    assert_cmpint (sliders.length, EQ, 2);
    var volume = sliders[0];
    var microphone = sliders[1];
    var symbols = all (display, typeof (SoundIndicator.Symbol));
    var mic_symbol = (SoundIndicator.Symbol) symbols[0];
    var volume_symbol = (SoundIndicator.Symbol) symbols[1];

    // What the server has is shown
    wait_for (() => Math.fabs (volume.adjustment.value - 0.5) < 0.01);
    wait_for (() => Math.fabs (microphone.adjustment.value - 0.4) < 0.01);
    wait_for (() => volume.active && microphone.active);
    wait_for (() => tooltip_says (display, "Volume: 50%"));
    wait_for (() => volume_symbol.state == "normal");

    // Speakers and headphones: only the likeliest port of a card is listed until another is used
    wait_for (() => item_for (popover, "analog-output-headphones") != null);
    assert_null (item_for (popover, "analog-output"));
    assert_null (item_for (popover, "hdmi-output-0"));
    var speakers = item_for (popover, "analog-output-speaker");
    var headphones = item_for (popover, "analog-output-headphones");
    wait_for (() => speakers.visible);
    assert_false (headphones.visible);
    assert_cmpstr (speakers.device.icon_name, EQ, "computer");
    assert_cmpstr (headphones.device.icon_name, EQ, "audio-headphones");

    sliders_and_switches (display, volume, microphone, mic_symbol, volume_symbol);
    keys (indicator, shell, notifications, volume);
    choosing_headphones (popover, music);
    microphone_in_use (popover, display);
    a_headset (popover);
    a_bluetooth_player (popover, bluez, bluez_service, bluetooth);
    settings_button (popover);

    // New keys are grabbed again
    while (shell.calls.try_pop () != null) {}
    Sound.Indicator.settings.set_strv ("volume-mute", { "<Super>m" });
    var calls = "";
    wait_for (() => {
        var call = shell.calls.try_pop ();
        calls += call == null ? "" : call + ";";
        return "grab <Super>m" in calls;
    });
    assert_true (calls.has_prefix ("ungrab 5;"));

    // The server going away is noticed and it is connected to again
    forget_calls ();
    Fake.context_state (PulseAudio.Context.State.FAILED);
    wait_call ("connect-as io.elementary.desktop.wingpanel.sound");
    wait_call ("connect-as org.wingpanel.indicator.sound");

    window.destroy ();
    shell_service.quit ();
    notification_service.quit ();
    bluez_service.quit ();
    music_service.quit ();
}

private static void sliders_and_switches (Gtk.Widget display, Sound.Widgets.Scale volume,
                                          Sound.Widgets.Scale microphone, SoundIndicator.Symbol mic_symbol,
                                          SoundIndicator.Symbol volume_symbol) {
    forget_calls ();
    volume.adjustment.value = 0.8;
    wait_call ("sink-volume #0 80");
    wait_for (() => volume_symbol.state == "high");
    assert_cmpstr (volume.icon, EQ, "audio-volume-high-symbolic");
    volume.adjustment.value = 0.2;
    wait_call ("sink-volume #0 20");
    assert_cmpstr (volume.icon, EQ, "audio-volume-low-symbolic");
    microphone.adjustment.value = 0.7;
    wait_call ("source-volume alsa_in 70");

    volume.active = false;
    wait_call ("sink-mute #0 1");
    Fake.sink (0, "alsa_out", 0, "analog-output-speaker", true, 20);
    Fake.event (SINK, CHANGE, 0);
    wait_for (() => volume_symbol.state == "disabled");
    assert_cmpstr (volume.icon, EQ, "audio-volume-muted-symbolic");
    wait_for (() => tooltip_says (display, "Volume: 0%") && tooltip_says (display, "Middle-click to unmute"));

    // Something trying to play while muted is pointed out, for a while after it gave up
    Fake.sink (0, "alsa_out", 0, "analog-output-speaker", true, 20, 2, true);
    Fake.event (SINK, CHANGE, 0);
    wait_for (() => volume_symbol.state == "disabled-blocking");
    Fake.sink (0, "alsa_out", 0, "analog-output-speaker", true, 20);
    Fake.event (SINK, CHANGE, 0);
    settle ();
    assert_cmpstr (volume_symbol.state, EQ, "disabled-blocking");
    wait_for (() => volume_symbol.state == "disabled");

    // Middle click on the panel icon
    forget_calls ();
    Signal.emit_by_name (display, "volume-press-event");
    wait_call ("sink-mute #0 0");
    Fake.sink (0, "alsa_out", 0, "analog-output-speaker", false, 20);
    Fake.event (SINK, CHANGE, 0);
    wait_for (() => volume.active);

    Signal.emit_by_name (display, "mic-press-event");
    wait_call ("source-mute #1 1");
    assert_false ("source-mute #2" in said);
    Fake.source (1, "alsa_in", 0, "analog-input-mic", true, 70);
    Fake.event (SOURCE, CHANGE, 1);
    wait_for (() => !microphone.active && mic_symbol.state == "disabled");
    assert_cmpstr (microphone.icon, EQ, "indicator-microphone-muted-symbolic");
    forget_calls ();
    microphone.active = true;
    wait_call ("source-mute #1 0");
    Fake.source (1, "alsa_in", 0, "analog-input-mic", false, 70);
    Fake.event (SOURCE, CHANGE, 1);
    wait_for (() => microphone.icon == "indicator-microphone-symbolic");

    forget_calls ();
    volume.active = false;
    wait_call ("sink-mute #0 1");
    volume.active = true;
    settle ();

    // A louder than normal limit stretches the slider
    Sound.Indicator.settings.set_double ("max-volume", 150);
    wait_for (() => Math.fabs (volume.adjustment.value - 0.2 / 1.5) < 0.01);
    Sound.Indicator.settings.set_double ("max-volume", 100);
    wait_for (() => Math.fabs (volume.adjustment.value - 0.2) < 0.01);
}

private static void press (FakeShell shell, uint action) {
    shell.accelerator_activated (action, new HashTable<string, Variant> (str_hash, str_equal));
}

private static void keys (Sound.Indicator indicator, FakeShell shell, FakeNotifications notifications,
                          Sound.Widgets.Scale volume) {
    settle (1200);
    forget_calls ();
    press (shell, 1);
    wait_call ("sink-volume #0 26");
    assert_cmpstr (next_call (notifications.calls), EQ, "audio-volume-low-symbolic 26");
    press (shell, 3);
    wait_call ("sink-volume #0 20");
    assert_cmpstr (next_call (notifications.calls), EQ, "audio-volume-low-symbolic 20");
    press (shell, 5);
    wait_call ("sink-mute #0 1");
    next_call (notifications.calls);

    // With the menu open the change is heard instead of announced
    forget_calls ();
    indicator.opened ();
    assert_cmpstr (next_call (notifications.calls), EQ, "close");
    press (shell, 1);
    wait_call ("play audio-volume-change");
    assert_null (notifications.calls.try_pop ());
    indicator.closed ();
}

private static void choosing_headphones (Gtk.Widget popover, FakePlayer music) {
    var headphones = item_for (popover, "analog-output-headphones");
    forget_calls ();
    nth<Gtk.CheckButton> (headphones).active = true;
    wait_call ("sink-port alsa_out analog-output-headphones");
    Fake.sink (0, "alsa_out", 0, "analog-output-headphones", false, 26);
    Fake.event (SINK, CHANGE, 0);
    wait_for (() => headphones.device.is_default);
    wait_for (() => headphones.visible);
    var preferred = Sound.Indicator.settings.get_value ("preferred-devices");
    int32 last_used;
    assert_true (preferred.lookup ("alsa_card:analog-output-headphones", "i", out last_used));

    // Unplugging them pauses the music
    settle ();
    while (music.calls.try_pop () != null) {}
    Fake.sink (0, "alsa_out", 0, "analog-output-speaker", false, 26);
    Fake.event (SINK, CHANGE, 0);
    assert_cmpstr (next_call (music.calls), EQ, "Pause");
}

private static void microphone_in_use (Gtk.Widget popover, Gtk.Widget display) {
    var revealers = all (display, typeof (Gtk.Revealer));
    var mic = (Gtk.Revealer) revealers[1];
    assert_false (mic.reveal_child);
    Fake.source (1, "alsa_in", 0, "analog-input-mic", false, 70, true);
    Fake.event (SOURCE, CHANGE, 1);
    wait_for (() => mic.reveal_child);
    Fake.source (1, "alsa_in", 0, "analog-input-mic", false, 70);
    Fake.event (SOURCE, CHANGE, 1);
    wait_for (() => !mic.reveal_child);
}

private static void a_headset (Gtk.Widget popover) {
    Fake.card (1, "bluez_card", "Headset", "headset", null, "headset-head-unit");
    Fake.port (1, "headset-output", "Headset", false, true, 40, "headset-head-unit=30,a2dp-sink=40");
    Fake.port (1, "headset-input", "Headset Mic", true, true, 30, "headset-head-unit=30");
    Fake.event (CARD, NEW, 1);
    wait_for (() => item_for (popover, "headset-output") != null && item_for (popover, "headset-input") != null);
    var output = item_for (popover, "headset-output");
    assert_cmpstr (output.device.display_name, EQ, "Headset: Headset");
    assert_cmpstr (output.device.icon_name, EQ, "audio-headset");

    // It needs its better profile first, which brings a new sink
    forget_calls ();
    nth<Gtk.CheckButton> (output).active = true;
    wait_call ("card-profile 1 a2dp-sink");
    Fake.card (1, "bluez_card", "Headset", "headset", null, "a2dp-sink");
    Fake.event (CARD, CHANGE, 1);
    Fake.sink (5, "bluez_out", 1, "headset-output", false, 70);
    Fake.event (SINK, NEW, 5);
    wait_call ("default-sink bluez_out");
    Fake.restore_entry ("sink-input-by-application-name:Music");
    Fake.restore_entry ("source-output-by-application-name:Recorder");
    Fake.server ("bluez_out", "alsa_in");
    Fake.event (SERVER, CHANGE, 0);
    wait_call ("restore sink-input-by-application-name:Music bluez_out");
    wait_for (() => output.device.is_default);

    var input = item_for (popover, "headset-input");
    forget_calls ();
    nth<Gtk.CheckButton> (input).active = true;
    wait_call ("card-profile 1 headset-head-unit");
    Fake.card (1, "bluez_card", "Headset", "headset", null, "headset-head-unit");
    Fake.event (CARD, CHANGE, 1);
    Fake.source (6, "bluez_in", 1, "headset-input", false, 80);
    Fake.event (SOURCE, NEW, 6);
    wait_call ("default-source bluez_in");
    Fake.server ("bluez_out", "bluez_in");
    Fake.event (SERVER, CHANGE, 0);
    wait_call ("restore source-output-by-application-name:Recorder bluez_in");
    wait_for (() => input.device.is_default);

    var device = output.device;
    var freed = 0;
    output.weak_ref (() => freed++);
    input.weak_ref (() => freed++);
    output = null;
    input = null;
    input = item_for (popover, "headset-input");
    var input_device = input.device;
    input = null;
    Fake.event (SOURCE, REMOVE, 6);
    wait_for (() => input_device.source_name == null);
    Fake.event (SINK, REMOVE, 5);
    wait_for (() => device.sink_name == null);
    assert_null (device.card_sink_name);
    Fake.event (CARD, REMOVE, 1);
    wait_for (() => item_for (popover, "headset-output") == null);
    assert_null (item_for (popover, "headset-input"));
    wait_for (() => freed == 2);

    // An unplugged port is taken off the list
    Fake.port (0, "analog-output-headphones", "Headphones", false, false, 90, DUPLEX + "=65", "headphone");
    Fake.event (CARD, CHANGE, 0);
    wait_for (() => item_for (popover, "analog-output-headphones") == null);
}

private static void a_bluetooth_player (Gtk.Widget popover, FakeBlueZ bluez, Service service,
                                        FakeBlueZPlayer player) {
    const string DEVICE = "/org/bluez/hci0/dev_1";
    const string PLAYER = "/org/bluez/hci0/dev_1/player0";
    var device_properties = new HashTable<string, Variant> (str_hash, str_equal);
    device_properties["Name"] = "Car Stereo";
    device_properties["Icon"] = "phone";
    var device = new HashTable<string, HashTable<string, Variant>> (str_hash, str_equal);
    device["org.bluez.Device1"] = device_properties;

    // BlueZ leaves out what the phone did not say, the title included
    var track = new HashTable<string, Variant> (str_hash, str_equal);
    track["Album"] = "Road Songs";
    var player_properties = new HashTable<string, Variant> (str_hash, str_equal);
    player_properties["Name"] = "Player";
    player_properties["Status"] = "paused";
    player_properties["Device"] = new ObjectPath (DEVICE);
    player_properties["Track"] = track;
    var media = new HashTable<string, HashTable<string, Variant>> (str_hash, str_equal);
    media["org.bluez.MediaPlayer1"] = player_properties;

    var rows = all (popover, typeof (Sound.Widgets.PlayerRow)).length;
    bluez.interfaces_added (new ObjectPath (DEVICE), device);
    bluez.interfaces_added (new ObjectPath (PLAYER), media);
    wait_for (() => shows (popover, "Car Stereo"));
    assert_cmpuint (all (popover, typeof (Sound.Widgets.PlayerRow)).length, EQ, rows + 1);
    var row = (Sound.Widgets.PlayerRow) all (popover, typeof (Sound.Widgets.PlayerRow))[0];

    var changed = new VariantBuilder (VariantType.VARDICT);
    var now = new VariantBuilder (VariantType.VARDICT);
    now.add ("{sv}", "Title", new Variant.string ("Next Road"));
    now.add ("{sv}", "Artist", new Variant.string ("Driver"));
    changed.add ("{sv}", "Track", now.end ());
    changed.add ("{sv}", "Status", new Variant.string ("playing"));
    service.emit (PLAYER, "org.freedesktop.DBus.Properties", "PropertiesChanged",
                  new Variant ("(sa{sv}as)", "org.bluez.MediaPlayer1", changed, null));
    wait_for (() => shows (row, "Next Road") && shows (row, "Driver"));
    wait_for (() => row.is_playing);

    var untitled = new VariantBuilder (VariantType.VARDICT);
    var album_only = new VariantBuilder (VariantType.VARDICT);
    album_only.add ("{sv}", "Album", new Variant.string ("Road Songs"));
    untitled.add ("{sv}", "Track", album_only.end ());
    untitled.add ("{sv}", "Status", new Variant.string ("paused"));
    service.emit (PLAYER, "org.freedesktop.DBus.Properties", "PropertiesChanged",
                  new Variant ("(sa{sv}as)", "org.bluez.MediaPlayer1", untitled, null));
    wait_for (() => !row.is_playing);
    changed = new VariantBuilder (VariantType.VARDICT);
    changed.add ("{sv}", "Status", new Variant.string ("playing"));
    service.emit (PLAYER, "org.freedesktop.DBus.Properties", "PropertiesChanged",
                  new Variant ("(sa{sv}as)", "org.bluez.MediaPlayer1", changed, null));
    wait_for (() => row.is_playing);

    var buttons = all (row, typeof (Gtk.Button));
    for (int i = 0; i < buttons.length; i++) {
        var button = (Gtk.Button) buttons[i];
        if (button.icon_name == "media-playback-pause-symbolic") {
            button.clicked ();
            assert_cmpstr (next_call (player.calls), EQ, "Pause");
        } else if (button.icon_name == "media-skip-forward-symbolic") {
            button.clicked ();
            assert_cmpstr (next_call (player.calls), EQ, "Next");
        } else if (button.icon_name == "media-skip-backward-symbolic") {
            button.clicked ();
            assert_cmpstr (next_call (player.calls), EQ, "Previous");
        }
    }

    bluez.interfaces_removed (new ObjectPath (PLAYER), { "org.bluez.MediaPlayer1" });
    wait_for (() => !shows (popover, "Next Road"));
}

private static void settings_button (Gtk.Widget popover) {
    var opened = Path.build_filename (Environment.get_variable ("XDG_DATA_HOME"), "opened");
    FileUtils.remove (opened);
    var item = nth<Wingpanel.PopoverMenuItem> (popover);
    item.clicked ();
    // The file is there before the address is in it
    string uri = "";
    wait_for (() => {
        try {
            return FileUtils.get_contents (opened, out uri) && uri.has_suffix ("\n");
        } catch (Error e) {
            return false;
        }
    });
    assert_cmpstr (uri.strip (), EQ, "settings://sound");
}

// A program that records the settings address it is opened with
private static void fake_settings_app () throws Error {
    var data = Environment.get_variable ("XDG_DATA_HOME");
    var apps = Path.build_filename (data, "applications");
    DirUtils.create_with_parents (apps, 0700);
    var script = Path.build_filename (data, "open.sh");
    FileUtils.set_contents (script, "#!/bin/sh\necho \"$1\" > '%s/opened'\n".printf (data));
    FileUtils.chmod (script, 0700);
    FileUtils.set_contents (
        Path.build_filename (apps, "fake-settings.desktop"),
        "[Desktop Entry]\nType=Application\nName=Settings\nExec=/bin/sh '%s' %%u\n".printf (script)
        + "MimeType=x-scheme-handler/settings;\n"
    );
    FileUtils.set_contents (Path.build_filename (apps, "mimeapps.list"),
                            "[Default Applications]\nx-scheme-handler/settings=fake-settings.desktop\n");
}

public static int main (string[] args) {
    if (!PrivateBus.up ()) {
        return 77;
    }
    try {
        fake_settings_app ();
    } catch (Error e) {
        error (e.message);
    }
    if (!Gtk.init_check ()) {
        return 77;
    }
    Test.init (ref args);
    Log.set_always_fatal (LogLevelFlags.LEVEL_ERROR | LogLevelFlags.LEVEL_CRITICAL);
    Granite.init ();
    Test.add_func ("/indicator", indicator);
    return Test.run ();
}
