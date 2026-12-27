// The media player rows and the casting row, driven by a fake MPRIS player and a fake sharing service

[DBus (name = "org.mpris.MediaPlayer2")]
public class FakeApp : Object {
    [DBus (visible = false)]
    public int raised = 0;

    public string identity { owned get; set; default = "Fake Player"; }
    public string desktop_entry { owned get; set; default = "fake-player"; }
    public bool can_raise { get; set; default = false; }

    public void raise () throws DBusError, IOError {
        AtomicInt.inc (ref raised);
    }
}

[DBus (name = "org.mpris.MediaPlayer2.Player")]
public class FakePlayer : Object {
    [DBus (visible = false)]
    public AsyncQueue<string> calls = new AsyncQueue<string> ();
    [DBus (visible = false)]
    public string status = "Paused";

    public string playback_status { owned get { return status; } }
    public HashTable<string, Variant> metadata { owned get; set; }
    public bool can_go_next { get; set; default = true; }
    public bool can_go_previous { get; set; default = false; }
    public bool can_play { get; set; default = true; }
    public bool can_pause { get; set; default = true; }
    public bool can_seek { get; set; default = true; }
    [DBus (name = "Position")]
    public int64 elapsed { get; set; default = 65 * TimeSpan.SECOND; }
    public bool shuffle { get; set; default = false; }
    public string loop_status { owned get; set; default = "None"; }

    public signal void seeked (int64 position);

    public void next () throws DBusError, IOError { calls.push ("Next"); }
    public void previous () throws DBusError, IOError { calls.push ("Previous"); }
    public void pause () throws DBusError, IOError { calls.push ("Pause"); }
    public void play () throws DBusError, IOError { calls.push ("Play"); }
    public void stop () throws DBusError, IOError { calls.push ("Stop"); }
    public void play_pause () throws DBusError, IOError { calls.push ("PlayPause"); }
    public void set_position (ObjectPath track_id, int64 position) throws DBusError, IOError {
        calls.push ("SetPosition %s %s".printf (track_id, position.to_string ()));
    }
}

[DBus (name = "com.oculusdesktop.AudioNetwork1")]
public class FakeSharing : Object {
    [DBus (visible = false)]
    public AsyncQueue<string> calls = new AsyncQueue<string> ();

    public string cast_state { owned get; set; default = "{}"; }

    public void stop_cast () throws DBusError, IOError { calls.push ("StopCast"); }
}

// A service on the session bus answering on its own thread, because the indicator calls players synchronously
class Service {
    private MainContext context = new MainContext ();
    private MainLoop loop;
    private DBusConnection connection;
    private Thread<void> thread;
    private string path;

    public Service (string name, string path, FakeApp? app, Object main_object) {
        this.path = path;
        loop = new MainLoop (context);
        var ready = new AsyncQueue<string> ();
        thread = new Thread<void> ("service", () => {
            context.push_thread_default ();
            try {
                connection = new DBusConnection.for_address_sync (
                    BusType.SESSION.get_address_sync (),
                    DBusConnectionFlags.AUTHENTICATION_CLIENT | DBusConnectionFlags.MESSAGE_BUS_CONNECTION
                );
                if (app != null) {
                    connection.register_object (path, app);
                    connection.register_object (path, (FakePlayer) main_object);
                } else {
                    connection.register_object (path, (FakeSharing) main_object);
                }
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

    public void changed (string iface, string property, Variant value) {
        var builder = new VariantBuilder (VariantType.VARDICT);
        builder.add ("{sv}", property, value);
        try {
            connection.emit_signal (
                null, path, "org.freedesktop.DBus.Properties", "PropertiesChanged",
                new Variant ("(sa{sv}as)", iface, builder, null)
            );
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

delegate bool Condition ();

static void wait_for (Condition condition) {
    var deadline = get_monotonic_time () + 10 * TimeSpan.SECOND;
    while (!condition ()) {
        assert_true (get_monotonic_time () < deadline);
        if (!MainContext.default ().iteration (false)) {
            Thread.usleep (1000);
        }
    }
}

static string next_call (AsyncQueue<string> calls) {
    string? call = null;
    wait_for (() => (call = calls.try_pop ()) != null);
    return call;
}

static void collect (Gtk.Widget root, Type type, GenericArray<Gtk.Widget> found) {
    if (root.get_type ().is_a (type)) {
        found.add (root);
    }
    for (var child = root.get_first_child (); child != null; child = child.get_next_sibling ()) {
        collect (child, type, found);
    }
}

static GenericArray<Gtk.Widget> all (Gtk.Widget root, Type type) {
    var found = new GenericArray<Gtk.Widget> ();
    collect (root, type, found);
    return found;
}

static Gtk.Button? icon_button (Gtk.Widget root, string icon) {
    var buttons = all (root, typeof (Gtk.Button));
    foreach (unowned var widget in buttons.data) {
        if (((Gtk.Button) widget).icon_name == icon) {
            return (Gtk.Button) widget;
        }
    }
    return null;
}

static bool shows (Gtk.Widget root, string text) {
    var labels = all (root, typeof (Gtk.Label));
    foreach (unowned var widget in labels.data) {
        if (((Gtk.Label) widget).label == text && widget.visible) {
            return true;
        }
    }
    return false;
}

static HashTable<string, Variant> track (string title, string artist) {
    var data = new HashTable<string, Variant> (str_hash, str_equal);
    data["xesam:title"] = new Variant.string (title);
    data["xesam:artist"] = new Variant.strv ({ artist, "Guest" });
    data["xesam:album"] = new Variant.string ("The Album");
    data["mpris:trackid"] = new Variant.object_path ("/track/1");
    data["mpris:length"] = new Variant.int64 (3725 * TimeSpan.SECOND);
    return data;
}

static void player () {
    var list = new Sound.Widgets.PlayerList ();
    var window = new Gtk.Window () { child = list, default_width = 400 };
    window.present ();
    int closed = 0;
    list.close.connect (() => closed++);

    var app = new FakeApp ();
    var fake = new FakePlayer ();
    fake.metadata = track ("First Song", "Singer");
    var service = new Service ("org.mpris.MediaPlayer2.fake", "/org/mpris/MediaPlayer2", app, fake);

    wait_for (() => all (list, typeof (Sound.Widgets.PlayerRow)).length == 1);
    var row = (Sound.Widgets.PlayerRow) all (list, typeof (Sound.Widgets.PlayerRow))[0];
    wait_for (() => shows (row, "First Song"));
    assert_true (shows (row, "Singer, Guest"));
    assert_false (row.is_playing);
    assert_true (row.is_running);
    assert_nonnull (row.app_info);
    assert_cmpstr (row.app_info.get_id (), EQ, "fake-player.desktop");
    assert_true (icon_button (row, "media-skip-forward-symbolic").sensitive);
    assert_false (icon_button (row, "media-skip-backward-symbolic").sensitive);

    // Position, length, shuffle and repeat are asked for after the row appears
    wait_for (() => shows (row, "1:05") && shows (row, "1:02:05"));
    var shuffle = icon_button (row, "media-playlist-shuffle-symbolic");
    var repeat = icon_button (row, "media-playlist-repeat-symbolic");
    wait_for (() => shuffle.visible && repeat.visible);

    icon_button (row, "media-playback-start-symbolic").clicked ();
    assert_cmpstr (next_call (fake.calls), EQ, "PlayPause");
    icon_button (row, "media-skip-forward-symbolic").clicked ();
    assert_cmpstr (next_call (fake.calls), EQ, "Next");

    // Shuffle and repeat follow what the player answers, not the click
    shuffle.clicked ();
    wait_for (() => fake.shuffle);
    service.changed ("org.mpris.MediaPlayer2.Player", "Shuffle", new Variant.boolean (true));
    wait_for (() => ((Gtk.ToggleButton) shuffle).active);
    repeat.clicked ();
    wait_for (() => fake.loop_status == "Playlist");
    service.changed ("org.mpris.MediaPlayer2.Player", "LoopStatus", new Variant.string ("Track"));
    wait_for (() => repeat.tooltip_text == "Repeating this track");

    var seek = (Gtk.Scale) all (row, typeof (Gtk.Scale))[0];
    bool handled;
    Signal.emit_by_name (seek, "change-value", Gtk.ScrollType.JUMP, 120.0, out handled);
    assert_cmpstr (next_call (fake.calls), EQ, "SetPosition /track/1 120000000");
    service.changed ("org.mpris.MediaPlayer2.Player", "CanSeek", new Variant.boolean (false));
    wait_for (() => !seek.sensitive);

    fake.status = "Playing";
    service.changed ("org.mpris.MediaPlayer2.Player", "PlaybackStatus", new Variant.string ("Playing"));
    wait_for (() => row.is_playing);
    assert_nonnull (icon_button (row, "media-playback-pause-symbolic"));

    list.pause_all ();
    assert_cmpstr (next_call (fake.calls), EQ, "Pause");

    fake.metadata = track ("Second Song", "Band");
    Variant metadata = fake.metadata;
    service.changed ("org.mpris.MediaPlayer2.Player", "Metadata", metadata);
    wait_for (() => shows (row, "Second Song"));
    assert_true (shows (row, "Band, Guest"));

    service.quit ();
    wait_for (() => all (list, typeof (Sound.Widgets.PlayerRow)).length == 0);
    window.destroy ();
}

// A player that takes calls and never answers does not hold up the panel, or the other players
static void hung_player () {
    var context = new MainContext (); // never run
    DBusConnection hung;
    var app = new FakeApp ();
    var fake = new FakePlayer ();
    fake.metadata = track ("Stuck", "Nobody");
    try {
        hung = new DBusConnection.for_address_sync (
            BusType.SESSION.get_address_sync (),
            DBusConnectionFlags.AUTHENTICATION_CLIENT | DBusConnectionFlags.MESSAGE_BUS_CONNECTION
        );
        context.push_thread_default ();
        hung.register_object ("/org/mpris/MediaPlayer2", app);
        hung.register_object ("/org/mpris/MediaPlayer2", fake);
        context.pop_thread_default ();
        hung.call_sync ("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "RequestName",
                        new Variant ("(su)", "org.mpris.MediaPlayer2.hung", 0), null, DBusCallFlags.NONE, -1);
    } catch (Error e) {
        error (e.message);
    }

    var good = new FakePlayer ();
    good.metadata = track ("Still Here", "Singer");
    var service = new Service ("org.mpris.MediaPlayer2.good", "/org/mpris/MediaPlayer2", new FakeApp (), good);

    var started = get_monotonic_time ();
    var list = new Sound.Widgets.PlayerList ();
    var window = new Gtk.Window () { child = list, default_width = 400 };
    window.present ();
    wait_for (() => shows (list, "Still Here"));
    assert_true (get_monotonic_time () - started < 5 * TimeSpan.SECOND);
    assert_cmpint (all (list, typeof (Sound.Widgets.PlayerRow)).length, EQ, 1);

    service.quit ();
    try {
        hung.close_sync ();
    } catch (Error e) {
        error (e.message);
    }
    wait_for (() => all (list, typeof (Sound.Widgets.PlayerRow)).length == 0);
    window.destroy ();
}

static void default_player () {
    Sound.Indicator.settings.set_strv ("last-title-info", { "fake-player.desktop", "Old Song", "Old Singer", "" });
    var info = new DesktopAppInfo ("fake-player.desktop");
    assert_nonnull (info);
    var row = new Sound.Widgets.PlayerRow.default (info);
    // What was last heard is remembered until the player starts again
    assert_true (shows (row, "Old Song"));
    assert_true (shows (row, "Old Singer"));
    assert_false (row.is_running);
    row.compact = true;
    assert_false (shows (row, "Old Singer"));
    assert_false (icon_button (row, "media-skip-forward-symbolic").visible);

    Sound.Indicator.settings.set_strv ("last-title-info", {});
    var fresh = new Sound.Widgets.PlayerRow.default (info);
    assert_true (shows (fresh, "Fake Player App"));
    assert_true (shows (fresh, "Not playing"));
}

static void casting () {
    var sharing = new FakeSharing ();
    var service = new Service ("com.oculusdesktop.AudioNetwork1", "/com/oculusdesktop/AudioNetwork1", null, sharing);
    var row = new Sound.Widgets.CastRow ();
    assert_false (row.visible);

    // The row hears of changes once it is connected
    wait_for (() => {
        service.changed ("com.oculusdesktop.AudioNetwork1", "CastState", new Variant.string (
            """{"state": "starting", "name": "Living Room TV"}"""));
        return row.casting;
    });
    assert_cmpstr (row.device_name, EQ, "Living Room TV");
    assert_true (shows (row, "Casting to Living Room TV"));
    assert_true (shows (row, "Sound from this computer"));
    assert_true (shows (row, "Starting…"));

    Condition publish_song = () => shows (row, "Tune") && shows (row, "Paused on the device");
    service.changed ("com.oculusdesktop.AudioNetwork1", "CastState", new Variant.string (
        """{"state": "playing", "name": "TV", "player_state": "PAUSED",
            "track": {"title": "Tune", "artist": "Someone", "art": "file:///nonexistent.png"}}"""));
    wait_for (publish_song);
    assert_true (shows (row, "Someone"));

    service.changed ("com.oculusdesktop.AudioNetwork1", "CastState", new Variant.string (
        """{"state": "playing", "name": "TV", "mode": "screen", "player_state": "BUFFERING"}"""));
    wait_for (() => shows (row, "Screen") && shows (row, "Buffering…"));
    assert_false (shows (row, "Someone"));

    icon_button (row, "media-playback-stop-symbolic").clicked ();
    assert_cmpstr (next_call (sharing.calls), EQ, "StopCast");

    service.quit ();
    wait_for (() => !row.casting);
    assert_false (row.visible);
}

static void panel_icon () {
    var display = new Sound.DisplayWidget ();
    var revealers = all (display, typeof (Gtk.Revealer));
    var cast = (Gtk.Revealer) revealers[0];
    var mic = (Gtk.Revealer) revealers[1];
    assert_false (cast.reveal_child || mic.reveal_child);
    display.casting = true;
    display.show_mic = true;
    assert_true (cast.reveal_child && mic.reveal_child);

    var symbols = all (display, typeof (SoundIndicator.Symbol));
    var mic_symbol = (SoundIndicator.Symbol) symbols[0];
    display.mic_muted = true;
    wait_for (() => mic_symbol.state == "disabled");
    display.mic_muted = false;
    wait_for (() => mic_symbol.state == "normal");
}

static void volume_scale () {
    var scale = new Sound.Widgets.Scale (new Gtk.Adjustment (0.5, 0, 1, 0.1, 0, 0));
    var mute = (Gtk.ToggleButton) all (scale, typeof (Gtk.ToggleButton))[0];
    var slider = (Gtk.Scale) all (scale, typeof (Gtk.Scale))[0];
    scale.icon = "audio-volume-low-symbolic";
    assert_cmpstr (mute.icon_name, EQ, "audio-volume-low-symbolic");
    assert_cmpstr (mute.tooltip_text, EQ, "Mute");
    mute.active = false;
    assert_false (scale.active);
    assert_false (slider.sensitive);
    assert_cmpstr (mute.tooltip_text, EQ, "Unmute");
}

static void fake_player_app () throws Error {
    var apps = Path.build_filename (Environment.get_variable ("XDG_DATA_HOME"), "applications");
    DirUtils.create_with_parents (apps, 0700);
    FileUtils.set_contents (
        Path.build_filename (apps, "fake-player.desktop"),
        "[Desktop Entry]\nType=Application\nName=Fake Player App\nExec=true\n"
    );
}

public static int main (string[] args) {
    if (!PrivateBus.up ()) {
        return 77;
    }
    try {
        fake_player_app ();
    } catch (Error e) {
        error (e.message);
    }
    if (!Gtk.init_check ()) {
        return 77;
    }
    Test.init (ref args);
    Log.set_always_fatal (LogLevelFlags.LEVEL_ERROR | LogLevelFlags.LEVEL_CRITICAL);
    Granite.init ();
    // The rows use the indicator's settings, which exist once its class does
    var indicator_class = typeof (Sound.Indicator).class_ref ();
    assert_nonnull (indicator_class);
    Test.add_func ("/player", player);
    Test.add_func ("/player/default", default_player);
    Test.add_func ("/player/hung", hung_player);
    Test.add_func ("/casting", casting);
    Test.add_func ("/panel-icon", panel_icon);
    Test.add_func ("/volume-scale", volume_scale);
    return Test.run ();
}
