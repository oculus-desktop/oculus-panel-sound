/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

/* Shown while this computer's sound is cast to a Chromecast: where to, and the song the device says it is playing now
 * (not the one the player started most recently, which the device reaches a few seconds later). Comes from the audio
 * network service and stays hidden when there is none or nothing is cast. */
public class Sound.Widgets.CastRow : Gtk.Box {
    /* Casting now, and to what */
    public bool casting { get; private set; default = false; }
    public string device_name { get; private set; default = ""; }

    private DBusProxy? service = null;
    private Gtk.Image cover;
    private Gtk.Label where_label;
    private Gtk.Label title_label;
    private Gtk.Label artist_label;
    private Gtk.Label status_label;
    private string shown_art = "";
    private string loaded_art = "";
    private const int COVER_SIZE = 48;

    construct {
        orientation = VERTICAL;
        spacing = 0;
        visible = false;

        cover = new Gtk.Image.from_icon_name ("audio-x-generic-symbolic") {
            pixel_size = COVER_SIZE,
            valign = CENTER
        };
        cover.add_css_class ("card");

        where_label = new Gtk.Label ("") {
            xalign = 0,
            ellipsize = END
        };
        where_label.add_css_class (Granite.CssClass.DIM);
        where_label.add_css_class (Granite.CssClass.SMALL);

        title_label = new Gtk.Label ("") {
            xalign = 0,
            ellipsize = END,
            max_width_chars = 24
        };
        title_label.add_css_class ("heading");

        artist_label = new Gtk.Label ("") {
            xalign = 0,
            ellipsize = END,
            max_width_chars = 24
        };

        status_label = new Gtk.Label ("") {
            xalign = 0,
            ellipsize = END,
            max_width_chars = 24
        };
        status_label.add_css_class (Granite.CssClass.DIM);
        status_label.add_css_class (Granite.CssClass.SMALL);

        var stop = new Gtk.Button.from_icon_name ("media-playback-stop-symbolic") {
            tooltip_text = _("Stop casting"),
            valign = CENTER
        };
        stop.add_css_class (Granite.STYLE_CLASS_FLAT);

        var text = new Gtk.Box (VERTICAL, 0) {
            hexpand = true,
            valign = CENTER
        };
        text.append (where_label);
        text.append (title_label);
        text.append (artist_label);
        text.append (status_label);

        var line = new Gtk.Box (HORIZONTAL, 9) {
            margin_top = 6,
            margin_bottom = 6,
            margin_start = 12,
            margin_end = 6
        };
        line.append (cover);
        line.append (text);
        line.append (stop);

        append (line);
        append (new Gtk.Separator (HORIZONTAL));

        map.connect (() => load_cover.begin ());

        stop.clicked.connect (() => {
            if (service != null) {
                service.call.begin ("StopCast", null, DBusCallFlags.NONE, -1, null, (obj, res) => {
                    try {
                        service.call.end (res);
                    } catch (Error e) {
                        warning ("Could not stop casting: %s", e.message);
                    }
                });
            }
        });

        DBusProxy.create_for_bus.begin (
            BusType.SESSION, DBusProxyFlags.DO_NOT_AUTO_START, null,
            "com.oculusdesktop.AudioNetwork1", "/com/oculusdesktop/AudioNetwork1", "com.oculusdesktop.AudioNetwork1", null,
            (obj, res) => {
                try {
                    service = DBusProxy.create_for_bus.end (res);
                    service.g_properties_changed.connect (() => update ());
                    service.notify["g-name-owner"].connect (() => update ());
                    update ();
                } catch (Error e) {
                    debug ("The audio sharing service is not available: %s", e.message);
                }
            }
        );
    }

    private void update () {
        var value = service != null && service.get_name_owner () != null ? service.get_cached_property ("CastState") : null;
        Json.Object? state = null;
        try {
            if (value != null) {
                state = Json.from_string (value.get_string ()).get_object ();
            }
        } catch (Error e) {
            debug ("Cast state: %s", e.message);
        }

        var phase = state != null ? state.get_string_member_with_default ("state", "") : "";
        if (phase == "") {
            casting = false;
            device_name = "";
            visible = false;
            shown_art = "";
            loaded_art = "";
            return;
        }

        device_name = state.get_string_member_with_default ("name", "");
        casting = true;
        visible = true;
        where_label.label = _("Casting to %s").printf (device_name);

        string title = "";
        string artist = "";
        string art = "";
        if (state.has_member ("track")) {
            var track = state.get_object_member ("track");
            title = track.get_string_member_with_default ("title", "");
            artist = track.get_string_member_with_default ("artist", "");
            art = track.get_string_member_with_default ("art", "");
        }

        if (title == "") {
            title = state.get_string_member_with_default ("mode", "") == "screen" ? _("Screen") : _("Sound from this computer");
        }

        title_label.label = title;
        artist_label.label = artist;
        artist_label.visible = artist != "";

        var player = state.get_string_member_with_default ("player_state", "");
        if (phase == "starting") {
            status_label.label = _("Starting…");
        } else if (player == "BUFFERING" || player == "IDLE") {
            status_label.label = _("Buffering…");
        } else if (player == "PAUSED") {
            status_label.label = _("Paused on the device");
        } else {
            status_label.label = "";
        }

        status_label.visible = status_label.label != "";
        show_cover (art);
    }

    private void show_cover (string art) {
        if (art == shown_art) {
            return;
        }

        shown_art = art;
        if (art == "") {
            cover.icon_name = "audio-x-generic-symbolic";
            loaded_art = "";
            return;
        }

        load_cover.begin ();
    }

    /* Read once the row can be seen, at the size it is shown */
    private async void load_cover () {
        if (shown_art == loaded_art || !get_mapped ()) {
            return;
        }

        var wanted = shown_art;
        loaded_art = wanted;
        try {
            var texture = yield Sound.Services.ArtLoader.load (wanted, COVER_SIZE * scale_factor, null);
            if (wanted == shown_art) {
                cover.paintable = texture;
            }
        } catch (Error e) {
            debug ("Cover %s: %s", wanted, e.message);
            if (wanted == shown_art) {
                cover.icon_name = "audio-x-generic-symbolic";
            }
        }
    }
}
