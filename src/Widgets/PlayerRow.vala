/*
* SPDX-License-Identifier: GPL-2.0-or-later
* SPDX-FileCopyrightText: 2014 Ikey Doherty <ikey.doherty@gmail.com>
*                         2016-2025 elementary, Inc. (https://elementary.io)
*/

const int ICON_SIZE = 64;
const int COMPACT_ICON_SIZE = 24;
const string PLAYER_IFACE = "org.mpris.MediaPlayer2.Player";

/**
 * A PlayerRow is simply used to control and display information in a two-way
 * fashion with an underlying MPRIS provider (MediaPlayer2)
 * It is "designed" to be self contained and added to a large UI, enabling multiple
 * MPRIS clients to be controlled with multiple widgets
 */
public class Sound.Widgets.PlayerRow : Gtk.Box {
    private const string NOT_PLAYING = _("Not playing");

    public signal void close ();
    /* The player started or stopped playing */
    public signal void playback_changed ();
    public signal void volume_scrolled (Value event_value, Gtk.Adjustment adjustment);

    public bool is_playing { get; private set; default = false; }
    /* Monotonic time at which the player was last seen playing, 0 if it never was */
    public int64 last_played { get; private set; default = 0; }
    /* Whether there is a player behind this row, rather than a placeholder for the default one */
    public bool is_running {
        get {
            return client_ != null || mp_client != null;
        }
    }

    private bool compact_ = false;
    public bool compact {
        get {
            return compact_;
        } set {
            if (compact_ != value) {
                compact_ = value;
                update_visibility ();
            }
        }
    }

    private bool show_app_name_ = false;
    public bool show_app_name {
        get {
            return show_app_name_;
        } set {
            show_app_name_ = value;
            update_details ();
        }
    }

    private Gtk.Image background;
    private Gtk.Label title_label;
    private Gtk.Label artist_label;
    private Gtk.Label album_label;
    private Gtk.Grid titles;
    private Gtk.Button prev_btn;
    private Gtk.Button play_btn;
    private Gtk.Button next_btn;
    private Icon app_icon;
    private string identity = "";
    private string album = "";
    private Cancellable load_remote_art_cancel;

    private bool launched_by_indicator = false;
    private string app_name = _("Music player");
    private string last_art_url;

    public string mpris_name = "";

    private AppInfo? ainfo;

    private ulong properties_handler = 0;
    private ulong seeked_handler = 0;

    private Gtk.Box seek_box;
    private Gtk.Box progress_box;
    private Gtk.Label elapsed_label;
    private Gtk.Label length_label;
    private Gtk.Adjustment seek_adjustment;
    private Gtk.Scale seek_scale;
    private Gtk.ToggleButton shuffle_btn;
    private Gtk.ToggleButton repeat_btn;

    private string track_id = "";
    private int64 length = 0;
    private bool has_position = false;
    private bool can_seek = false;
    private bool shuffle = false;
    private string? loop_status = null;
    private bool has_shuffle = false;

    private uint poll_id = 0;
    private uint seek_id = 0;
    private bool pointer_down = false;
    private double? seek_target = null;
    /* Players can answer with the old position for a moment after a seek */
    private int64 ignore_position_until = 0;

    private Sound.Widgets.Scale volume_scale;
    private Gtk.Adjustment volume_adjustment;
    private bool updating_volume = false;
    private bool has_streams = false;

    public AppInfo? app_info {
        get {
            return ainfo;
        } set {
            ainfo = value;
            if (ainfo != null) {
                app_name = ainfo.get_display_name ();
                if (app_name == "") {
                    app_name = ainfo.get_name ();
                }
                var icon = value.get_icon ();
                if (icon != null) {
                    app_icon = icon;
                    background.gicon = app_icon;
                }
            }
        }
    }

    private Services.MprisClient? client_ = null;
    private Services.MediaPlayer? mp_client = null;

    public Services.MprisClient? client {
        get {
            return client_;
        } set {
            disconnect_from_client ();
            this.client_ = value;
            reset_player_state ();
            if (value != null) {
                string? desktop_entry = client.player.desktop_entry;
                if (desktop_entry != null && desktop_entry != "") {
                    app_info = new DesktopAppInfo ("%s.desktop".printf (desktop_entry));
                }

                refresh_from_client ();

                if (launched_by_indicator) {
                    Idle.add (() => {
                        try {
                            launched_by_indicator = false;
                            client.player.play_pause ();
                        } catch (Error e) {
                            warning ("Could not play/pause: %s", e.message);
                        }

                        return false;
                    });
                }
            } else {
                play_btn.icon_name = "media-playback-start-symbolic";
                prev_btn.sensitive = false;
                next_btn.sensitive = false;
                set_playing (false);
                /* A row that never had a player has nothing to remember */
                if (app_info != null && title_label.label != "") {
                    Sound.Indicator.settings.set_strv (
                        "last-title-info",
                        {
                            app_info.get_id (),
                            title_label.get_text (),
                            artist_label.get_text (),
                            last_art_url ?? ""
                        }
                    );
                }
                this.mpris_name = "";
            }
        }
    }

    /**
     * Create a new PlayerRow
     *
     * @param client The underlying MprisClient instance to use
     */
    public PlayerRow (Services.MprisClient mpris_client) {
        Object (client: mpris_client);
    }

    /**
     * Create a new PlayerRow for bluetooth controls
     *
     * @param client The underlying MediaPlayer instance to use
     */
    public PlayerRow.bluetooth (Services.MediaPlayer media_player_client, string name, string icon) {
        mp_client = media_player_client;

        app_icon = new ThemedIcon (icon);
        background.gicon = app_icon;
        title_label.label = name;
        artist_label.label = NOT_PLAYING;

        update_controls ();
    }

    /**
     * Create a new PlayerRow for the default player
     *
     * @param info The AppInfo of the default music player
     */
    public PlayerRow.default (AppInfo info) {
        Object (
            app_info: info,
            client: null
        );

        var title_info = Sound.Indicator.settings.get_strv ("last-title-info");
        if (title_info.length == 4) {
            if (title_info[0] == app_info.get_id ()) {
                title_label.label = title_info[1];
                artist_label.label = title_info[2];
                if (title_info[3] != "") {
                    update_art (title_info[3]);
                }

                return;
            }
        }

        title_label.label = app_name;
        artist_label.label = NOT_PLAYING;
    }

    class construct {
        set_css_name ("player-row");
    }

    construct {
        app_icon = new ThemedIcon ("multimedia-audio-player");

        load_remote_art_cancel = new Cancellable ();

        background = new Gtk.Image () {
            pixel_size = ICON_SIZE,
            gicon = app_icon
        };

        title_label = new_info_label (END);
        artist_label = new_info_label (CENTER);
        artist_label.add_css_class (Granite.CssClass.DIM);
        artist_label.add_css_class (Granite.CssClass.SMALL);
        album_label = new_info_label (START);
        album_label.add_css_class (Granite.CssClass.DIM);
        album_label.add_css_class (Granite.CssClass.SMALL);
        album_label.visible = false;

        titles = new Gtk.Grid () {
            column_spacing = 9,
            hexpand = true,
            valign = CENTER
        };
        titles.attach (background, 0, 0, 1, 3);
        titles.attach (title_label, 1, 0);
        titles.attach (artist_label, 1, 1);
        titles.attach (album_label, 1, 2);

        prev_btn = new Gtk.Button.from_icon_name (
            "media-skip-backward-symbolic"
        ) {
            sensitive = false,
            valign = CENTER
        };
        prev_btn.add_css_class (Granite.CssClass.CIRCULAR);

        play_btn = new Gtk.Button.from_icon_name (
            "media-playback-start-symbolic"
        ) {
            sensitive = true,
            valign = CENTER
        };
        play_btn.add_css_class (Granite.CssClass.CIRCULAR);

        next_btn = new Gtk.Button.from_icon_name (
            "media-skip-forward-symbolic"
        ) {
            sensitive = false,
            valign = CENTER
        };
        next_btn.add_css_class (Granite.CssClass.CIRCULAR);

        var header = new Gtk.Box (HORIZONTAL, 6) {
            margin_start = 12,
            margin_end = 12
        };
        header.append (titles);
        header.append (prev_btn);
        header.append (play_btn);
        header.append (next_btn);

        build_seek_box ();
        build_volume_scale ();

        orientation = VERTICAL;
        spacing = 6;
        append (header);
        append (seek_box);
        append (volume_scale);
        update_visibility ();

        map.connect (update_polling);
        unmap.connect (() => {
            pointer_down = false;
            update_polling ();
        });

        var gesture_click = new Gtk.GestureClick () {
            button = Gdk.BUTTON_PRIMARY
        };
        gesture_click.released.connect (raise_player);

        titles.add_controller (gesture_click);

        prev_btn.clicked.connect (() => {
            Idle.add (() => {
                if (!Thread.supported ()) {
                    warning ("Threading is not supported. DBus timeout could be blocking UI");
                    try {
                        if (mp_client == null && client.player.can_go_previous) {
                            client.player.previous ();
                        } else if (mp_client != null) {
                            mp_client.previous ();
                        }
                    } catch (Error e) {
                        warning ("Going to previous track probably failed (faulty MPRIS interface): %s", e.message);
                    }
                } else {
                    new Thread <void*> ("wingpanel_indicator_sound_dbus_backward_thread", () => {
                        try {
                            if (mp_client == null) {
                                client.player.previous ();
                            } else if (mp_client != null) {
                                mp_client.previous ();
                            }
                        } catch (Error e) {
                            warning ("Going to previous track probably failed (faulty MPRIS interface): %s", e.message);
                        }

                        return null;
                    });
                }

                return false;
            });
        });

        play_btn.clicked.connect (() => {
            if (!is_running) {
                /* The default player is not running yet: start it and play once it shows up */
                if (app_info != null) {
                    try {
                        launched_by_indicator = true;
                        app_info.launch (null, null);
                        close ();
                    } catch (Error e) {
                        warning ("Could not launch player: %s", e.message);
                    }
                }

                return;
            }

            Idle.add (() => {
                if (!Thread.supported ()) {
                    warning ("Threading is not supported. DBus timeout could be blocking UI");
                    try {
                        if (mp_client == null) {
                            client.player.play_pause ();
                        } else if (mp_client != null) {
                            if (mp_client.status == "playing") {
                                mp_client.pause ();
                            } else {
                                mp_client.play ();
                            }
                            update_play_status ();
                        }
                    } catch (Error e) {
                        warning ("Playing/Pausing probably failed (faulty MPRIS interface): %s", e.message);
                    }
                } else {
                    new Thread <void*> ("wingpanel_indicator_sound_dbus_backward_thread", () => {
                        try {
                            if (mp_client == null) {
                                client.player.play_pause ();
                            } else if (mp_client != null) {
                                if (mp_client.status == "playing") {
                                    mp_client.pause ();
                                } else {
                                    mp_client.play ();
                                }
                                update_play_status ();
                            }
                        } catch (Error e) {
                            warning ("Playing/Pausing probably failed (faulty MPRIS interface): %s", e.message);
                        }

                        return null;
                    });
                }

                return false;
            });
        });

        next_btn.clicked.connect (() => {
            Idle.add (() => {
                if (!Thread.supported ()) {
                    warning ("Threading is not supported. DBus timeout could be blocking UI");
                    try {
                        if (mp_client == null && client.player.can_go_next) {
                            client.player.next ();
                        } else if (mp_client != null) {
                            mp_client.next ();
                        }
                    } catch (Error e) {
                        warning ("Going to next track probably failed (faulty MPRIS interface): %s", e.message);
                    }
                } else {
                    new Thread <void*> ("wingpanel_indicator_sound_dbus_forward_thread", () => {
                        try {
                            if (mp_client == null) {
                                client.player.next ();
                            } else if (mp_client != null) {
                                mp_client.next ();
                            }
                        } catch (Error e) {
                            warning ("Going to next track probably failed (faulty MPRIS interface): %s", e.message);
                        }

                        return null;
                    });
                }

                return false;
            });
        });
    }

    private void refresh_from_client () {
        connect_to_client ();
        update_play_status ();
        update_from_meta ();
        update_controls ();
        load_player_properties.begin (client);
    }

    private void disconnect_from_client () {
        if (client_ == null) {
            return;
        }

        if (properties_handler != 0) {
            client_.prop.disconnect (properties_handler);
            properties_handler = 0;
        }

        if (seeked_handler != 0) {
            client_.player.disconnect (seeked_handler);
            seeked_handler = 0;
        }
    }

    private void reset_player_state () {
        track_id = "";
        length = 0;
        has_position = false;
        can_seek = false;
        has_shuffle = false;
        loop_status = null;
        identity = "";
        album = "";
        seek_target = null;
        if (seek_id != 0) {
            Source.remove (seek_id);
            seek_id = 0;
        }

        /* Not there yet while the construct properties are being set */
        if (seek_box != null) {
            update_options ();
            update_seek ();
            update_details ();
            update_streams ();
            update_polling ();
        }
    }

    private void connect_to_client () {
        if (properties_handler != 0) {
            return;
        }

        seeked_handler = client.player.seeked.connect ((position) => {
            ignore_position_until = 0;
            set_position_value (position);
        });

        properties_handler = client.prop.properties_changed.connect ((i, p, inv) => {
            if (i == "org.mpris.MediaPlayer2.Player") {
                /* Handle mediaplayer2 iface */
                p.foreach ((k, v) => {
                    if (k == "Metadata") {
                        Idle.add (() => {
                            update_from_meta ();
                            return false;
                        });
                    } else if (k == "PlaybackStatus") {
                        Idle.add (() => {
                            update_play_status ();
                            return false;
                        });
                    } else if (k == "CanGoNext" || k == "CanGoPrevious") {
                        Idle.add (() => {
                            update_controls ();
                            return false;
                        });
                    } else if (k == "Shuffle") {
                        has_shuffle = true;
                        shuffle = v.get_boolean ();
                        update_options ();
                    } else if (k == "LoopStatus") {
                        loop_status = v.get_string ();
                        update_options ();
                    } else if (k == "CanSeek") {
                        can_seek = v.get_boolean ();
                        update_seek ();
                    }
                });
            }
        });
    }

    private void raise_player (Gtk.GestureClick gesture, int n_press, double x, double y) {
        try {
            close ();
            if (client != null && client.player.can_raise) {
                if (!Thread.supported ()) {
                    warning ("Threading is not supported. DBus timeout could be blocking UI");
                    try {
                        client.player.raise ();
                    } catch (Error e) {
                        warning ("Raising the player probably failed (faulty MPRIS interface): %s", e.message);
                    }
                } else {
                    new Thread <void*> ("wingpanel_indicator_sound_dbus_backward_thread", () => {
                        try {
                            client.player.raise ();
                        } catch (Error e) {
                            warning ("Raising the player probably failed (faulty MPRIS interface): %s", e.message);
                        }
                        return null;
                      });
                }
            } else if (app_info != null) {
                app_info.launch (null, null);
            }
        } catch (Error e) {
            warning ("Could not launch player");
        }

        gesture.set_state (CLAIMED);
        gesture.reset ();
    }

    /**
     * Update play status based on player requirements
     */
    private void update_play_status () {
        if (client == null) {
            return;
        }

        set_playing (client.player.playback_status == "Playing");
        refresh_position.begin ();

        if (client.player.playback_status == "Playing") {
            play_btn.icon_name = "media-playback-pause-symbolic";
        } else {
            play_btn.icon_name = "media-playback-start-symbolic";
        }

        /**
         * If a player is no longer playing and doesn't have a desktop info,
         * hide it since it offers no value to display it. This applies for web
         * browsers, but in theory any app could have temporary MPRIS playback.
         */
        if (client.player.playback_status == "Stopped" && app_info == null) {
            visible = false;
        } else {
            visible = true;
        }
    }

    /**
     * Update prev/next sensitivity based on player requirements
     */
    private void update_controls () {
        if (mp_client == null && client == null) {
            return;
        }

        if (mp_client == null) {
            prev_btn.sensitive = client.player.can_go_previous;
            next_btn.sensitive = client.player.can_go_next;
        } else {
            prev_btn.sensitive = true;
            next_btn.sensitive = true;
        }
    }

    /**
     * Utility, handle updating the album art
     */
    private void update_art (string uri) {
        /* A download for the previous track must not replace this art */
        load_remote_art_cancel.cancel ();
        load_remote_art_cancel = new Cancellable ();

        if (!uri.has_prefix ("file://") && !uri.has_prefix ("http")) {
            show_app_icon ();
            return;
        }

        if (uri.has_prefix ("file://")) {
            string fname = uri.split ("file://")[1];

            /**
            * For some MPRIS sources, e.g. flatpak based Chromium, we can see strange file uri like "file:///tmp/.com.google.Chrome.{Hash}",
            * but files being stored in users runtime directory, and we should handle it properly to display albumArt.
            * According to MPRIS spec (https://specifications.freedesktop.org/mpris-spec/latest/#Bus-Name-Policy)
            * we wont get actual app name, because chrome developers set it to `chromium` as DBUS name,
            * e.g. 'org.mpris.MediaPlayer2.chromium.instance33959'. But it has no connection to actual app name and files folder.
            *
            * Tested version of Chrom(e/ium): 129.0.6668.100
            * One of possible solutions: to use RegExp.
            *
            * To be reviewed in future.
            */
            if (! FileUtils.test (fname, FileTest.EXISTS)) {
                string folder_pattern = "^(/tmp/.)(?<appName>([a-zA-Z]*[.]){2}([a-zA-Z]*)).*$";
                Regex temp_regex = new Regex (folder_pattern);
                MatchInfo regex_match;
                if (temp_regex.match (fname, 0, out regex_match)) {
                    var app_name = regex_match.fetch_named ("appName");

                    fname = Path.build_path (Path.DIR_SEPARATOR_S, GLib.Environment.get_user_runtime_dir (), ".flatpak", app_name, fname);
                }
            }

            if (!FileUtils.test (fname, FileTest.EXISTS)) {
                show_app_icon ();
                return;
            }

            background.gicon = new FileIcon (File.new_for_path (fname));
            background.get_style_context ().set_scale (1);
            background.add_css_class (Granite.CssClass.CARD);
        } else {
            load_remote_art.begin (uri);
        }
    }

    private async void load_remote_art (string uri) {
        var file = GLib.File.new_for_uri (uri);
        var cancellable = load_remote_art_cancel;
        try {
            var stream = yield file.read_async (Priority.DEFAULT, cancellable);
            var pixbuf = yield new Gdk.Pixbuf.from_stream_async (stream, cancellable);
            if (pixbuf != null) {
                background.gicon = pixbuf;
                background.get_style_context ().set_scale (1);
                background.add_css_class (Granite.CssClass.CARD);
            }
        } catch (Error e) {
            if (!(e is IOError.CANCELLED)) {
                show_app_icon ();
            }
        }
    }

    private void show_app_icon () {
        background.gicon = app_icon;
        background.get_style_context ().set_scale (scale_factor);
        background.remove_css_class (Granite.CssClass.CARD);
    }

    /**
     * Update display info such as artist, the background image, etc.
     */
    protected void update_from_meta () {
        var metadata = client.player.metadata;
        if ("mpris:artUrl" in metadata) {
            var url = metadata["mpris:artUrl"].get_string ();
            if (url != last_art_url) {
                update_art (url);
                last_art_url = url;
            }
        } else {
            last_art_url = "";
            load_remote_art_cancel.cancel ();
            show_app_icon ();
        }

        string title;
        if ("xesam:title" in metadata && metadata["xesam:title"].is_of_type (VariantType.STRING)
            && metadata["xesam:title"].get_string () != "") {
            title = metadata["xesam:title"].get_string ();
        } else {
            title = app_name;
        }

        title_label.label = title;

        if ("xesam:artist" in metadata && metadata["xesam:artist"].is_of_type (VariantType.STRING_ARRAY)) {
            (unowned string)[] artists = metadata["xesam:artist"].get_strv ();
            artist_label.label = string.joinv (", ", artists);
        } else {
            if (client.player.playback_status == "Playing") {
                artist_label.label = _("Unknown Artist");
            } else {
                artist_label.label = NOT_PLAYING;
            }
        }

        album = "";
        if ("xesam:album" in metadata && metadata["xesam:album"].is_of_type (VariantType.STRING)) {
            album = metadata["xesam:album"].get_string ();
        }

        var new_track_id = "";
        if ("mpris:trackid" in metadata) {
            var value = metadata["mpris:trackid"];
            /* Spotify sends a string where the specification asks for an object path */
            if (value.is_of_type (VariantType.STRING) || value.is_of_type (VariantType.OBJECT_PATH)) {
                new_track_id = value.get_string ();
            }
        }

        if (new_track_id != track_id) {
            track_id = new_track_id;
            has_position = false;
            seek_target = null;
            ignore_position_until = 0;
        }

        length = 0;
        if ("mpris:length" in metadata) {
            var value = metadata["mpris:length"];
            if (value.is_of_type (VariantType.INT64)) {
                length = value.get_int64 ();
            } else if (value.is_of_type (VariantType.UINT64)) {
                length = (int64) value.get_uint64 ();
            }
        }

        update_details ();
        update_seek ();
        refresh_position.begin ();
    }

    public void update_play (string playing, string title, string artist) {
        if (playing != "") {
            set_playing (playing == "playing");

            switch (playing) {
                case "playing":
                    play_btn.icon_name = "media-playback-pause-symbolic";
                    break;
                default:
                    /* Stopped, Paused */
                    play_btn.icon_name = "media-playback-start-symbolic";
                    break;
            }
        }

        if (title != "" && artist != "") {
            title_label.label = title;
            artist_label.label = artist;
        }
    }

    private Gtk.Label new_info_label (Gtk.Align valign) {
        return new Gtk.Label (null) {
            ellipsize = END,
            max_width_chars = 16,
            width_chars = 16,
            valign = valign,
            xalign = 0
        };
    }

    private void set_playing (bool playing) {
        if (playing || is_playing) {
            last_played = GLib.get_monotonic_time ();
        }

        if (playing != is_playing) {
            is_playing = playing;
            playback_changed ();
        }
    }

    private void update_visibility () {
        background.pixel_size = compact ? COMPACT_ICON_SIZE : ICON_SIZE;
        artist_label.visible = !compact;
        prev_btn.visible = !compact;
        next_btn.visible = !compact;
        /* Alone beside a compact icon, the title takes the whole height to be centred on it */
        title_label.vexpand = compact;
        title_label.valign = compact ? Gtk.Align.CENTER : Gtk.Align.END;
        update_details ();
        update_seek ();
        update_options ();
        update_streams ();
        update_polling ();
    }

    private void update_details () {
        if (album_label == null) {
            return;
        }

        var name = identity != "" ? identity : (app_info != null ? app_name : "");
        var details = album;
        if (show_app_name && name != "" && name != title_label.label) {
            details = details == "" ? name : "%s · %s".printf (details, name);
        }

        album_label.label = details;
        album_label.visible = !compact && details != "";

        string[] tooltip = { title_label.label, artist_label.label };
        if (album != "") {
            tooltip += album;
        }
        titles.tooltip_text = string.joinv ("\n", tooltip);
    }

    private void build_seek_box () {
        elapsed_label = new_time_label ();
        length_label = new_time_label ();

        seek_adjustment = new Gtk.Adjustment (0, 0, 1, 5, 15, 0);
        seek_scale = new Gtk.Scale (HORIZONTAL, seek_adjustment) {
            draw_value = false,
            hexpand = true
        };
        seek_scale.update_property (Gtk.AccessibleProperty.LABEL, _("Playback position"), -1);

        /* Values are in seconds. A seek is sent once the slider is let go of, not for every step of a drag */
        seek_scale.change_value.connect ((scroll, value) => {
            if (!can_seek) {
                return true;
            }

            seek_target = value.clamp (0, seek_adjustment.upper);
            elapsed_label.label = format_time (seek_target);
            if (!pointer_down) {
                queue_seek ();
            }

            return false;
        });

        var pointer = new Gtk.EventControllerLegacy () {
            propagation_phase = CAPTURE
        };
        pointer.event.connect ((event) => {
            var type = event.get_event_type ();
            if (type == Gdk.EventType.BUTTON_PRESS || type == Gdk.EventType.TOUCH_BEGIN) {
                pointer_down = true;
            } else if (type == Gdk.EventType.BUTTON_RELEASE || type == Gdk.EventType.TOUCH_END
                       || type == Gdk.EventType.TOUCH_CANCEL) {
                pointer_down = false;
                if (seek_target != null) {
                    queue_seek ();
                }
            }

            return Gdk.EVENT_PROPAGATE;
        });
        seek_scale.add_controller (pointer);

        progress_box = new Gtk.Box (HORIZONTAL, 6) {
            hexpand = true
        };
        progress_box.append (elapsed_label);
        progress_box.append (seek_scale);
        progress_box.append (length_label);

        shuffle_btn = new Gtk.ToggleButton () {
            icon_name = "media-playlist-shuffle-symbolic",
            tooltip_text = _("Shuffle"),
            valign = CENTER
        };
        shuffle_btn.add_css_class (Granite.CssClass.CIRCULAR);
        shuffle_btn.clicked.connect (() => {
            /* The player is the source of truth: the button follows its answer */
            shuffle_btn.active = shuffle;
            set_player_property.begin ("Shuffle", new Variant.boolean (!shuffle));
        });

        repeat_btn = new Gtk.ToggleButton () {
            icon_name = "media-playlist-repeat-symbolic",
            valign = CENTER
        };
        repeat_btn.add_css_class (Granite.CssClass.CIRCULAR);
        repeat_btn.clicked.connect (() => {
            repeat_btn.active = loop_status != "None";

            unowned var next = "Playlist";
            if (loop_status == "Playlist") {
                next = "Track";
            } else if (loop_status == "Track") {
                next = "None";
            }

            set_player_property.begin ("LoopStatus", new Variant.string (next));
        });

        seek_box = new Gtk.Box (HORIZONTAL, 6) {
            margin_start = 12,
            margin_end = 12,
            halign = FILL
        };
        seek_box.append (progress_box);
        seek_box.append (shuffle_btn);
        seek_box.append (repeat_btn);
    }

    private Gtk.Label new_time_label () {
        var label = new Gtk.Label (null);
        label.add_css_class ("time");
        label.add_css_class (Granite.CssClass.SMALL);
        label.add_css_class (Granite.CssClass.DIM);
        return label;
    }

    private static string format_time (double seconds) {
        var total = (int) seconds;
        if (total >= 3600) {
            return "%d:%02d:%02d".printf (total / 3600, total / 60 % 60, total % 60);
        }

        return "%d:%02d".printf (total / 60, total % 60);
    }

    private void update_seek () {
        if (seek_box == null) {
            return;
        }

        var show = length > 0 && has_position;
        progress_box.visible = show;
        if (show) {
            seek_adjustment.upper = (double) length / TimeSpan.SECOND;
            length_label.label = format_time (seek_adjustment.upper);
            seek_scale.sensitive = can_seek && track_id.has_prefix ("/") && Variant.is_object_path (track_id)
                                   && track_id != "/org/mpris/MediaPlayer2/TrackList/NoTrack";
        }

        seek_box.visible = !compact && (show || shuffle_btn.visible || repeat_btn.visible);
        /* Keep shuffle and repeat at the end when there is no progress to show */
        seek_box.halign = show ? Gtk.Align.FILL : Gtk.Align.END;
    }

    private void update_options () {
        if (seek_box == null) {
            return;
        }

        shuffle_btn.visible = has_shuffle;
        shuffle_btn.active = shuffle;

        repeat_btn.visible = loop_status != null;
        repeat_btn.active = loop_status != null && loop_status != "None";
        repeat_btn.icon_name = loop_status == "Track" ? "media-playlist-repeat-song-symbolic"
                                                      : "media-playlist-repeat-symbolic";
        if (loop_status == "Track") {
            repeat_btn.tooltip_text = _("Repeating this track");
        } else if (loop_status == "Playlist") {
            repeat_btn.tooltip_text = _("Repeating all");
        } else {
            repeat_btn.tooltip_text = _("Repeat");
        }

        update_seek ();
    }

    private async Variant? get_property_of (Services.MprisClient source, string iface, string property) {
        try {
            return yield source.prop.get_value (iface, property);
        } catch (Error e) {
            debug ("No %s on %s: %s", property, iface, e.message);
            return null;
        }
    }

    private async void load_player_properties (Services.MprisClient source) {
        var name = yield get_property_of (source, "org.mpris.MediaPlayer2", "Identity");
        var seekable = yield get_property_of (source, PLAYER_IFACE, "CanSeek");
        var shuffle_value = yield get_property_of (source, PLAYER_IFACE, "Shuffle");
        var loop_value = yield get_property_of (source, PLAYER_IFACE, "LoopStatus");

        /* The row may belong to another player by now */
        if (source != client) {
            return;
        }

        identity = name != null ? name.get_string () : "";
        can_seek = seekable != null && seekable.get_boolean ();
        has_shuffle = shuffle_value != null;
        shuffle = has_shuffle && shuffle_value.get_boolean ();
        loop_status = loop_value != null ? loop_value.get_string () : null;

        update_options ();
        update_details ();
        update_streams ();
    }

    private async void set_player_property (string property, Variant value) {
        if (client == null) {
            return;
        }

        try {
            yield client.prop.set_value (PLAYER_IFACE, property, value);
        } catch (Error e) {
            warning ("Could not set %s: %s", property, e.message);
        }
    }

    /* Position is only asked for while it can be seen */
    private void update_polling () {
        var wanted = client_ != null && !compact && get_mapped ();
        if (wanted && poll_id == 0) {
            refresh_position.begin ();
            poll_id = Timeout.add_seconds (1, () => {
                refresh_position.begin ();
                return Source.CONTINUE;
            });
        } else if (!wanted && poll_id != 0) {
            Source.remove (poll_id);
            poll_id = 0;
        }
    }

    private async void refresh_position () {
        var source = client;
        if (source == null || compact || !get_mapped ()) {
            return;
        }

        var requested_track = track_id;
        var value = yield get_property_of (source, PLAYER_IFACE, "Position");
        if (source != client || requested_track != track_id || GLib.get_monotonic_time () < ignore_position_until) {
            return;
        }

        if (value == null || !value.is_of_type (VariantType.INT64)) {
            has_position = false;
            update_seek ();
            return;
        }

        set_position_value (value.get_int64 ());
    }

    private void set_position_value (int64 position) {
        /* Don't move the slider from under the pointer */
        if (pointer_down || seek_target != null) {
            return;
        }

        has_position = true;
        update_seek ();
        seek_adjustment.value = (double) position / TimeSpan.SECOND;
        elapsed_label.label = format_time (seek_adjustment.value);
    }

    private void queue_seek () {
        if (seek_id != 0) {
            Source.remove (seek_id);
        }

        seek_id = Timeout.add (150, () => {
            seek_id = 0;
            send_seek.begin ();
            return Source.REMOVE;
        });
    }

    private async void send_seek () {
        if (client == null || seek_target == null) {
            seek_target = null;
            return;
        }

        var position = (int64) (seek_target * TimeSpan.SECOND);
        seek_target = null;
        ignore_position_until = GLib.get_monotonic_time () + 700 * TimeSpan.MILLISECOND;

        try {
            yield client.player.set_position (new ObjectPath (track_id), position);
        } catch (Error e) {
            warning ("Seeking failed: %s", e.message);
        }
    }

    private void build_volume_scale () {
        volume_adjustment = new Gtk.Adjustment (0, 0, 1, 0.05, 0.1, 0);
        volume_scale = new Sound.Widgets.Scale (volume_adjustment) {
            icon = "audio-volume-high-symbolic",
            margin_start = 6,
            visible = false
        };

        volume_adjustment.value_changed.connect (() => {
            if (!updating_volume) {
                Sound.Services.AppStreams.get_default ().set_volume (stream_ids (), volume_adjustment.value);
                update_volume_icon ();
            }
        });

        volume_scale.notify["active"].connect (() => {
            if (!updating_volume) {
                Sound.Services.AppStreams.get_default ().set_mute (stream_ids (), !volume_scale.active);
                update_volume_icon ();
            }
        });

        volume_scale.scroll_event.connect ((event_value) => {
            volume_scrolled (event_value, volume_adjustment);
        });

        var streams = Sound.Services.AppStreams.get_default ();
        ulong handler = streams.changed.connect (update_streams);
        destroy.connect (() => streams.disconnect (handler));
    }

    /* The names this player's audio streams may go by */
    private string[] stream_ids () {
        string[] ids = {};
        if (client != null) {
            var desktop_entry = client.player.desktop_entry;
            if (desktop_entry != null && desktop_entry != "") {
                ids += desktop_entry;
            }

            if (identity != "") {
                ids += identity;
            }
        }

        return ids;
    }

    private void update_streams () {
        if (volume_scale == null) {
            return;
        }

        double volume;
        bool mute;
        has_streams = Sound.Services.AppStreams.get_default ().lookup (stream_ids (), out volume, out mute);
        volume_scale.visible = has_streams && !compact;
        if (!has_streams) {
            return;
        }

        updating_volume = true;
        volume_adjustment.value = volume;
        volume_scale.active = !mute;
        updating_volume = false;
        update_volume_icon ();
    }

    private void update_volume_icon () {
        var volume = volume_adjustment.value;
        if (!volume_scale.active || volume <= 0) {
            volume_scale.icon = "audio-volume-muted-symbolic";
        } else if (volume <= 0.3) {
            volume_scale.icon = "audio-volume-low-symbolic";
        } else if (volume <= 0.7) {
            volume_scale.icon = "audio-volume-medium-symbolic";
        } else {
            volume_scale.icon = "audio-volume-high-symbolic";
        }
    }
}
