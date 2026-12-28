/*
 * Copyright 2015-2020 elementary, Inc. (https://elementary.io)
 *           2014 Ikey Doherty <ikey.doherty@gmail.com>
 *
 * This program is free software; you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation; either version 2 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
 * General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program.  If not, see <http://www.gnu.org/licenses/>.
 */

public class Sound.Widgets.PlayerList : Granite.Bin {
    public signal void close ();
    public signal void volume_scrolled (Value event_value, Gtk.Adjustment adjustment);

    public Sound.Services.ObjectManager object_manager;

    private AppInfo? default_player;
    private PlayerRow bluetooth_widget;
    private PlayerRow? default_widget;
    private HashTable<string,PlayerRow> ifaces;
    private Services.DBusImpl impl;
    /* Players that have appeared on the bus but don't have a row yet */
    private HashTable<string,uint> pending;
    /* Players being connected to */
    private GenericSet<string> connecting;
    private uint layout_id = 0;

    private Gtk.Box rows;

    construct {
        ifaces = new HashTable<string,PlayerRow> (str_hash, str_equal);

        pending = new HashTable<string,uint> (str_hash, str_equal);
        connecting = new GenericSet<string> (str_hash, str_equal);

        rows = new Gtk.Box (VERTICAL, 0);

        child = rows;
        margin_top = 6;
        margin_bottom = 3;

        Idle.add (() => {
            setup_dbus.begin ();
            return false;
        });

        object_manager = new Services.ObjectManager ();

        object_manager.media_player_added.connect ((media_player, name, icon) => {
            bluetooth_widget = new PlayerRow.bluetooth (media_player, name, icon);
            add_row (bluetooth_widget, true);
        });

        object_manager.media_player_removed.connect ((media_player) => {
            debug ("Media player %s removed", Services.cached_string (media_player, "Name"));
            remove_row (bluetooth_widget);
        });

        object_manager.media_player_status_changed.connect ((status, title, artist) => {
            bluetooth_widget.update_play (status, title, artist);
            if (status == "playing" && default_widget != null && default_widget.client != null
                && default_widget.client.playback_status == "Playing") {
                default_widget.client.player.play_pause.begin ((obj, res) => {
                    try {
                        ((Services.PlayerIface) obj).play_pause.end (res);
                    } catch (Error e) {
                        warning ("Could not pause: %s", e.message);
                    }
                });
            }
        });
    }

    public void update_default_player () {
        find_default_player.begin ();
    }

    /* The app database is read from disk, so off the panel's main loop */
    private async void find_default_player () {
        AppInfo? new_player = null;
        SourceFunc resume = find_default_player.callback;
        new Thread<void> ("sound-default-player", () => {
            new_player = AppInfo.get_default_for_type ("audio/x-vorbis+ogg", false);
            Idle.add ((owned) resume);
        });
        yield;

        if (new_player != null && (default_player == null || new_player.get_id () != default_player.get_id ())) {
            default_player = new_player;

            if (default_widget != null) {
                remove_row (default_widget);
            }

            default_widget = new PlayerRow.default (new_player);

            add_row (default_widget, true);
        }
    }

    private void add_row (PlayerRow row, bool first) {
        row.close.connect (() => {
            close ();
        });
        row.notify["visible"].connect (queue_layout);
        row.playback_changed.connect (queue_layout);
        row.volume_scrolled.connect ((event_value, adjustment) => {
            volume_scrolled (event_value, adjustment);
        });

        if (first) {
            rows.prepend (row);
        } else {
            rows.append (row);
        }

        queue_layout ();
    }

    private void remove_row (PlayerRow row) {
        rows.remove (row);
        queue_layout ();
    }

    private void queue_layout () {
        if (layout_id == 0) {
            layout_id = Idle.add (() => {
                layout_id = 0;
                update_layout ();
                return Source.REMOVE;
            });
        }
    }

    /**
     * Whatever is playing is shown in full. If nothing is, the player that played last is. Everything else is compact.
     */
    private void update_layout () {
        PlayerRow[] shown = {};
        for (var child = rows.get_first_child (); child != null; child = child.get_next_sibling ()) {
            if (child.visible) {
                shown += (PlayerRow) child;
            }
        }

        bool any_playing = false;
        PlayerRow? latest = null;
        foreach (unowned var row in shown) {
            any_playing = any_playing || row.is_playing;

            if (latest == null || row.last_played > latest.last_played
                || (row.last_played == latest.last_played && !latest.is_running && row.is_running)) {
                latest = row;
            }
        }

        for (int i = 0; i < shown.length; i++) {
            unowned var row = shown[i];
            row.compact = any_playing ? !row.is_playing : row != latest;
            row.show_app_name = shown.length > 1;

            if (i == 0) {
                row.remove_css_class ("separated");
            } else {
                row.add_css_class ("separated");
            }
        }
    }

    public void pause_all () {
        foreach (unowned var row in ifaces.get_values ()) {
            row.client.player.pause.begin ((obj, res) => {
                try {
                    ((Services.PlayerIface) obj).pause.end (res);
                } catch (Error e) {
                    warning ("Could not pause: %s", e.message);
                }
            });
        }
    }

    /**
     * Add an interface handler/widget to known list and UI
     *
     * @param name DBUS name (object path)
     * @param iface The constructed MprisClient instance
     */
    private void add_iface (string name, Services.MprisClient iface) {
        if ((default_player != null) && default_widget != null
            && (iface.desktop_entry == default_player.get_id ().replace (".desktop", ""))) {
            default_widget.mpris_name = name;
            default_widget.client = iface;
            ifaces.insert (name, default_widget);
            default_widget.visible = true;
            queue_layout ();
        } else {
            if (default_widget != null && default_widget.mpris_name == "") {
                default_widget.visible = false;
            }

            PlayerRow widg = new PlayerRow (iface);
            add_row (widg, false);
            ifaces.insert (name, widg);
        }
    }

    /**
     * Destroy an interface handler and remove from UI
     *
     * @param name DBUS name to remove handler for
     */
    private void destroy_iface (string name) {
        if (default_widget != null && default_widget.mpris_name == name) {
            default_widget.client = null;
        } else {
            var widg = ifaces[name];
            if (widg != null) {
                widg.client = null;
                remove_row (widg);
            }
        }

        ifaces.remove (name);

        if (default_widget != null) {
            if (ifaces.length != 0 && default_widget.mpris_name == "") {
                default_widget.visible = false;
            } else {
                default_widget.visible = true;
            }
        }

        queue_layout ();
    }

    /* Some versions of VLC register both "name" and "name.instanceN" */
    private bool is_known (string name) {
        foreach (unowned var known in ifaces.get_keys ()) {
            if (known == name || known.has_prefix (name + ".") || name.has_prefix (known + ".")) {
                return true;
            }
        }

        return false;
    }

    private void cancel_pending (string name) {
        connecting.remove (name);

        var id = pending[name];
        if (id != 0) {
            Source.remove (id);
            pending.remove (name);
        }
    }

    /**
     * Do basic dbus initialisation. Nothing here waits on a player: this is the panel's main loop, and a player that
     * does not answer would freeze it.
     */
    public async void setup_dbus () {
        try {
            impl = yield Bus.get_proxy (BusType.SESSION, "org.freedesktop.DBus", "/org/freedesktop/DBus");

            /* Also check for new mpris clients coming up while we're up */
            impl.name_owner_changed.connect (on_name_owner_changed);

            /* Search for existing players (launched prior to our start) */
            foreach (var name in yield impl.list_names ()) {
                if (name.has_prefix ("org.mpris.MediaPlayer2.")) {
                    add_player.begin (name);
                }
            }
        } catch (Error e) {
            warning ("Failed to initialise dbus: %s", e.message);
        }
    }

    private void on_name_owner_changed (string name, string old_owner, string new_owner) {
        if (!name.has_prefix ("org.mpris.MediaPlayer2.")) {
            return;
        }

        /* A player can be gone again before its row was added */
        cancel_pending (name);

        if (old_owner != "") {
            destroy_iface (name);
        } else {
            // delay the sync because otherwise the dbus properties are not yet intialized!
            pending[name] = Timeout.add (100, () => {
                pending.remove (name);
                add_player.begin (name);
                return Source.REMOVE;
            });
        }
    }

    private async void add_player (string name) {
        if (is_known (name)) {
            return;
        }

        connecting.add (name);
        var iface = yield new_iface (name);
        // Gone meanwhile, or another name of the same player got there first
        if (!connecting.remove (name) || is_known (name) || iface == null) {
            return;
        }

        add_iface (name, iface);
    }

    /**
     * Utility function, return a new iface instance, i.e. deal
     * with all the dbus cruft
     *
     * @param busname The busname to instaniate ifaces from
     * @return a new MprisClient, or null if errors occurred.
     */
    private async Services.MprisClient? new_iface (string busname) {
        try {
            // What a player leaves out of its changes is fetched again without waiting
            const DBusProxyFlags FLAGS = DBusProxyFlags.GET_INVALIDATED_PROPERTIES;
            Services.PlayerIface play = yield Bus.get_proxy (BusType.SESSION, busname, "/org/mpris/MediaPlayer2", FLAGS);

            // It did not answer: nothing is known about it
            if (((DBusProxy) play).get_cached_property_names () == null) {
                message ("%s does not answer", busname);
                return null;
            }

            Services.MprisIface root = yield Bus.get_proxy (BusType.SESSION, busname, "/org/mpris/MediaPlayer2", FLAGS);
            Services.DbusPropIface prop = yield Bus.get_proxy (BusType.SESSION, busname, "/org/mpris/MediaPlayer2");
            return new Services.MprisClient (play, root, prop);
        } catch (Error e) {
            message (e.message);
            return null;
        }
    }
}
