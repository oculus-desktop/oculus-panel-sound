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

    /* The service answers nothing for this long */
    public void busy (uint ms) {
        var started = new AsyncQueue<string> ();
        context.invoke (() => {
            started.push ("busy");
            Thread.usleep (ms * 1000);
            return Source.REMOVE;
        });
        started.pop ();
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

[DBus (name = "org.freedesktop.DBus.ObjectManager")]
public class FakeBlueZ : Object {
    public signal void interfaces_added (ObjectPath path,
                                         HashTable<string, HashTable<string, Variant>> interfaces);

    public HashTable<ObjectPath, HashTable<string, HashTable<string, Variant>>> get_managed_objects ()
        throws DBusError, IOError {
        return new HashTable<ObjectPath, HashTable<string, HashTable<string, Variant>>> (str_hash, str_equal);
    }
}

[DBus (name = "org.bluez.MediaPlayer1")]
public class FakeBlueZPlayer : Object {
    public void pause () throws DBusError, IOError {}
}

private const uint BUSY_MS = 600;

/* A player list with one player in it, on screen */
private class Shown {
    public FakeApp app = new FakeApp ();
    public FakePlayer fake = new FakePlayer ();
    public Service service;
    public Sound.Widgets.PlayerList list;
    public Gtk.Window window;
    public Sound.Widgets.PlayerRow row;

    public Shown (string? art = null, bool present = true) {
        fake.metadata = track ("First Song", "Singer");
        if (art != null) {
            var data = fake.metadata;
            data["mpris:artUrl"] = new Variant.string (art);
        }
        service = new Service ("org.mpris.MediaPlayer2.fake", "/org/mpris/MediaPlayer2", app, fake);
        list = new Sound.Widgets.PlayerList ();
        window = new Gtk.Window () { child = list, default_width = 400 };
        if (present) {
            window.present ();
        }
        wait_for (() => all (list, typeof (Sound.Widgets.PlayerRow)).length == 1);
        row = (Sound.Widgets.PlayerRow) all (list, typeof (Sound.Widgets.PlayerRow))[0];
        wait_for (() => shows (row, "First Song"));
    }

    public void close () {
        service.quit ();
        wait_for (() => all (list, typeof (Sound.Widgets.PlayerRow)).length == 0);
        window.destroy ();
    }
}

static void settle (uint ms = 300) {
    var end = get_monotonic_time () + ms * TimeSpan.MILLISECOND;
    wait_for (() => get_monotonic_time () > end);
}

static void stall_pause_all () {
    var shown = new Shown ();
    settle ();
    shown.service.busy (BUSY_MS);
    var stall = new Test.Stall ();
    shown.list.pause_all ();
    assert_true (stall.finish (BUSY_MS + 200) < Test.Stall.LIMIT_MS);
    assert_cmpstr (next_call (shown.fake.calls), EQ, "Pause");
    shown.close ();
}

static void stall_streams () {
    var shown = new Shown ();
    settle ();
    shown.service.busy (BUSY_MS);
    var stall = new Test.Stall ();
    Sound.Services.AppStreams.get_default ().changed ();
    assert_true (stall.finish (BUSY_MS + 200) < Test.Stall.LIMIT_MS);
    shown.close ();
}

static void stall_raise () {
    var shown = new Shown ();
    settle ();
    var titles = all (shown.row, typeof (Gtk.Grid))[0];
    var controllers = titles.observe_controllers ();
    Gtk.GestureClick? click = null;
    for (uint i = 0; i < controllers.get_n_items (); i++) {
        if (controllers.get_item (i) is Gtk.GestureClick) {
            click = (Gtk.GestureClick) controllers.get_item (i);
        }
    }
    shown.service.busy (BUSY_MS);
    var stall = new Test.Stall ();
    click.released (1, 0, 0);
    assert_true (stall.finish (BUSY_MS + 200) < Test.Stall.LIMIT_MS);
    shown.close ();
}

/* The phone starting to play pauses the default player, which may not be answering */
static void stall_phone_takes_over () {
    Sound.Indicator.settings.set_strv ("last-title-info", {});
    var bluez = new BlueZ ();
    var list = new Sound.Widgets.PlayerList ();
    var window = new Gtk.Window () { child = list, default_width = 400 };
    window.present ();
    list.update_default_player ();
    wait_for (() => shows (list, "Fake Player App"));

    var fake = new FakePlayer ();
    fake.status = "Playing";
    fake.metadata = track ("First Song", "Singer");
    var service = new Service ("org.mpris.MediaPlayer2.fake", "/org/mpris/MediaPlayer2", new FakeApp (), fake);
    wait_for (() => shows (list, "First Song"));
    bluez.appear (true);
    wait_for (() => shows (list, "Car Stereo"));
    settle ();

    service.busy (BUSY_MS);
    var stall = new Test.Stall ();
    list.object_manager.media_player_status_changed ("playing", "", "");
    assert_true (stall.finish (BUSY_MS + 200) < Test.Stall.LIMIT_MS);
    assert_cmpstr (next_call (fake.calls), EQ, "PlayPause");
    bluez.quit ();
    service.quit ();
    window.destroy ();
}

private class BlueZ {
    private FakeBlueZ manager = new FakeBlueZ ();
    private FakeBlueZPlayer player = new FakeBlueZPlayer ();
    private DBusConnection connection;
    private MainContext context = new MainContext ();
    private MainLoop loop;
    private Thread<void> thread;

    public BlueZ () {
        loop = new MainLoop (context);
        var ready = new AsyncQueue<string> ();
        thread = new Thread<void> ("bluez", () => {
            context.push_thread_default ();
            try {
                connection = new DBusConnection.for_address_sync (
                    BusType.SESSION.get_address_sync (),
                    DBusConnectionFlags.AUTHENTICATION_CLIENT | DBusConnectionFlags.MESSAGE_BUS_CONNECTION);
                connection.register_object ("/", manager);
                connection.register_object ("/org/bluez/hci0/dev_1/player0", player);
                connection.call_sync ("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus",
                                      "RequestName", new Variant ("(su)", "org.bluez", 0), null,
                                      DBusCallFlags.NONE, -1);
            } catch (Error e) {
                error (e.message);
            }
            ready.push ("ready");
            loop.run ();
            context.pop_thread_default ();
        });
        ready.pop ();
    }

    /* A phone's player; without the icon that BlueZ leaves out for some devices */
    public void appear (bool with_icon) {
        var device_properties = new HashTable<string, Variant> (str_hash, str_equal);
        device_properties["Name"] = "Car Stereo";
        if (with_icon) {
            device_properties["Icon"] = "phone";
        }
        var device = new HashTable<string, HashTable<string, Variant>> (str_hash, str_equal);
        device["org.bluez.Device1"] = device_properties;
        var player_properties = new HashTable<string, Variant> (str_hash, str_equal);
        player_properties["Name"] = "Player";
        player_properties["Status"] = "paused";
        player_properties["Device"] = new ObjectPath ("/org/bluez/hci0/dev_1");
        var media = new HashTable<string, HashTable<string, Variant>> (str_hash, str_equal);
        media["org.bluez.MediaPlayer1"] = player_properties;
        manager.interfaces_added (new ObjectPath ("/org/bluez/hci0/dev_1"), device);
        manager.interfaces_added (new ObjectPath ("/org/bluez/hci0/dev_1/player0"), media);
    }

    public void busy (uint ms) {
        var started = new AsyncQueue<string> ();
        context.invoke (() => {
            started.push ("busy");
            Thread.usleep (ms * 1000);
            return Source.REMOVE;
        });
        started.pop ();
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

static void stall_bluetooth_properties () {
    var bluez = new BlueZ ();
    var list = new Sound.Widgets.PlayerList ();
    var window = new Gtk.Window () { child = list };
    window.present ();
    settle ();
    bluez.appear (false);
    bluez.busy (BUSY_MS);
    var stall = new Test.Stall ();
    assert_true (stall.finish (BUSY_MS + 200) < Test.Stall.LIMIT_MS);
    assert_true (shows (list, "Car Stereo"));
    bluez.quit ();
    window.destroy ();
}

static void default_lookup () {
    var list = new Sound.Widgets.PlayerList ();
    list.update_default_player ();
    // The app database is not read while the panel waits
    assert_cmpint (all (list, typeof (Sound.Widgets.PlayerRow)).length, EQ, 0);
    wait_for (() => all (list, typeof (Sound.Widgets.PlayerRow)).length == 1);
}

static string cover (string name, int size) {
    var path = Path.build_filename (Environment.get_variable ("XDG_DATA_HOME"), name);
    var pixbuf = new Gdk.Pixbuf (Gdk.Colorspace.RGB, false, 8, size, size);
    pixbuf.fill (0x3366ccff);
    try {
        pixbuf.save (path, "png");
        return File.new_for_path (path).get_uri ();
    } catch (Error e) {
        error (e.message);
    }
}

/* The picture of a row is the first image in it */
static Gtk.Image picture (Gtk.Widget row) {
    return (Gtk.Image) all (row, typeof (Gtk.Image))[0];
}

static void art_size () {
    var shown = new Shown (cover ("big.png", 2000));
    var image = picture (shown.row);
    wait_for (() => image.paintable is Gdk.Texture);
    assert_cmpint (((Gdk.Texture) image.paintable).width, CompareOperator.LE, 64 * image.scale_factor);
    shown.close ();
}

static void art_closed () {
    var shown = new Shown (cover ("closed.png", 200), false);
    settle ();
    var image = picture (shown.row);
    assert_true (image.storage_type == Gtk.ImageType.ICON_NAME || image.storage_type == Gtk.ImageType.GICON);
    assert_false (image.gicon is FileIcon);
    shown.window.present ();
    wait_for (() => image.paintable is Gdk.Texture);
    shown.close ();
}

static void art_cached () {
    var url = cover ("same.png", 200);
    var first = new Shown (url);
    var image = picture (first.row);
    wait_for (() => image.paintable is Gdk.Texture);
    var texture = image.paintable;
    first.close ();
    var second = new Shown (url);
    var again = picture (second.row);
    wait_for (() => again.paintable is Gdk.Texture);
    assert_true (again.paintable == texture);
    second.close ();
}

static void set_art (Shown shown, string title, string url) {
    var data = track (title, "Singer");
    data["mpris:artUrl"] = new Variant.string (url);
    shown.fake.metadata = data;
    Variant metadata = shown.fake.metadata;
    shown.service.changed ("org.mpris.MediaPlayer2.Player", "Metadata", metadata);
    wait_for (() => shows (shown.row, title));
}

/* The old picture stays until the next one is ready, and goes if there turns out to be none */
static void art_replaced () {
    var shown = new Shown (cover ("one.png", 200));
    var image = picture (shown.row);
    wait_for (() => image.paintable is Gdk.Texture);
    var first = image.paintable;

    var next = cover ("two.png", 100);
    set_art (shown, "Second Song", next);
    assert_true (image.paintable != null);
    wait_for (() => image.paintable is Gdk.Texture && image.paintable != first);

    set_art (shown, "Third Song", "file:///nonexistent.png");
    wait_for (() => image.paintable == null);

    // A player that writes the next picture over the last one
    var second = cover ("two.png", 40);
    set_art (shown, "Fourth Song", second + "#again");
    set_art (shown, "Fifth Song", second);
    wait_for (() => image.paintable is Gdk.Texture);
    shown.close ();
}

/* Art addresses are URIs, with what a path may hold escaped; some players put the path in as it is */
static void art_encoded () {
    var uri = cover ("my cover #1.png", 100);
    assert_true ("%20" in uri);
    var shown = new Shown (uri);
    var image = picture (shown.row);
    wait_for (() => image.paintable is Gdk.Texture);
    shown.close ();

    cover ("100%25 raw.png", 100);
    var raw = "file://" + Path.build_filename (Environment.get_variable ("XDG_DATA_HOME"), "100%25 raw.png");
    shown = new Shown (raw);
    image = picture (shown.row);
    wait_for (() => image.paintable is Gdk.Texture);
    shown.close ();
}

static void cast_art () {
    var url = cover ("cast.png", 3000);
    var sharing = new FakeSharing ();
    var service = new Service ("com.oculusdesktop.AudioNetwork1", "/com/oculusdesktop/AudioNetwork1", null, sharing);
    var row = new Sound.Widgets.CastRow ();
    var window = new Gtk.Window () { child = row };
    window.present ();
    wait_for (() => {
        service.changed ("com.oculusdesktop.AudioNetwork1", "CastState", new Variant.string (
            """{"state": "starting", "name": "TV"}"""));
        return row.casting;
    });
    settle ();
    var image = picture (row);
    var stall = new Test.Stall ();
    service.changed ("com.oculusdesktop.AudioNetwork1", "CastState", new Variant.string (
        """{"state": "playing", "name": "TV", "track": {"title": "Tune", "art": "%s"}}""".printf (url)));
    wait_for (() => image.paintable is Gdk.Texture);
    assert_true (stall.finish (100) < Test.Stall.LIMIT_MS);
    assert_cmpint (((Gdk.Texture) image.paintable).width, CompareOperator.LE, 48 * image.scale_factor);
    service.quit ();
    window.destroy ();
}

static void row_freed () {
    var shown = new Shown (cover ("freed.png", 100));
    settle ();
    var freed = false;
    shown.row.weak_ref (() => { freed = true; });
    shown.row = null;
    shown.service.quit ();
    wait_for (() => all (shown.list, typeof (Sound.Widgets.PlayerRow)).length == 0);
    settle ();
    assert_true (freed);
    shown.window.destroy ();
}

static void fake_player_app () throws Error {
    var apps = Path.build_filename (Environment.get_variable ("XDG_DATA_HOME"), "applications");
    DirUtils.create_with_parents (apps, 0700);
    FileUtils.set_contents (
        Path.build_filename (apps, "fake-player.desktop"),
        "[Desktop Entry]\nType=Application\nName=Fake Player App\nExec=true\nMimeType=audio/x-vorbis+ogg;\n"
    );
    FileUtils.set_contents (Path.build_filename (apps, "mimeapps.list"),
                            "[Default Applications]\naudio/x-vorbis+ogg=fake-player.desktop\n");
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
    GLib.Test.init (ref args);
    Log.set_always_fatal (LogLevelFlags.LEVEL_ERROR | LogLevelFlags.LEVEL_CRITICAL);
    Granite.init ();
    // The rows use the indicator's settings, which exist once its class does
    var indicator_class = typeof (Sound.Indicator).class_ref ();
    assert_nonnull (indicator_class);
    GLib.Test.add_func ("/player", player);
    GLib.Test.add_func ("/player/default", default_player);
    GLib.Test.add_func ("/player/hung", hung_player);
    GLib.Test.add_func ("/casting", casting);
    GLib.Test.add_func ("/panel-icon", panel_icon);
    GLib.Test.add_func ("/volume-scale", volume_scale);
    GLib.Test.add_func ("/stall/pause-all", stall_pause_all);
    GLib.Test.add_func ("/stall/streams", stall_streams);
    GLib.Test.add_func ("/stall/raise", stall_raise);
    GLib.Test.add_func ("/stall/phone-takes-over", stall_phone_takes_over);
    GLib.Test.add_func ("/stall/bluetooth-properties", stall_bluetooth_properties);
    GLib.Test.add_func ("/player/default-lookup", default_lookup);
    GLib.Test.add_func ("/art/size", art_size);
    GLib.Test.add_func ("/art/closed", art_closed);
    GLib.Test.add_func ("/art/cached", art_cached);
    GLib.Test.add_func ("/art/encoded", art_encoded);
    GLib.Test.add_func ("/art/cast", cast_art);
    GLib.Test.add_func ("/art/replaced", art_replaced);
    GLib.Test.add_func ("/player/freed", row_freed);
    return GLib.Test.run ();
}
