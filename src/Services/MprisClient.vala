/*
* Copyright 2014 Ikey Doherty <ikey.doherty@gmail.com>
*           2018 elementary, Inc. (https://elementary.io)
*
* This program is free software; you can redistribute it and/or
* modify it under the terms of the GNU General Public
* License as published by the Free Software Foundation; either
* version 2 of the License, or (at your option) any later version.
*
* This program is distributed in the hope that it will be useful,
* but WITHOUT ANY WARRANTY; without even the implied warranty of
* MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
* General Public License for more details.
*
* You should have received a copy of the GNU General Public License
* along with this program.  If not, see <http://www.gnu.org/licenses/>.
*/

namespace Sound.Services {

/*
 * A property as the proxy has it. The getters Vala generates ask the service, and wait, for one that is not cached,
 * which would freeze the panel; so the interfaces declare none.
 */
public Variant? cached_property (Object proxy, string name, VariantType type) {
    var value = ((DBusProxy) proxy).get_cached_property (name);
    return value != null && value.is_of_type (type) ? value : null;
}

public string cached_string (Object proxy, string name) {
    var value = cached_property (proxy, name, VariantType.STRING);
    return value != null ? value.get_string () : "";
}

public bool cached_bool (Object proxy, string name) {
    var value = cached_property (proxy, name, VariantType.BOOLEAN);
    return value != null && value.get_boolean ();
}

/**
 * A media player, as last heard from
 */
public class MprisClient : Object {
    public PlayerIface player { construct set; get; }
    public MprisIface root { construct set; get; }
    public DbusPropIface prop { construct set; get; }

    public string playback_status { owned get { return cached_string (player, "PlaybackStatus"); } }
    public bool can_go_next { get { return cached_bool (player, "CanGoNext"); } }
    public bool can_go_previous { get { return cached_bool (player, "CanGoPrevious"); } }
    public string desktop_entry { owned get { return cached_string (root, "DesktopEntry"); } }
    public bool can_raise { get { return cached_bool (root, "CanRaise"); } }

    public HashTable<string,Variant> metadata {
        owned get {
            var table = new HashTable<string,Variant> (str_hash, str_equal);
            var value = cached_property (player, "Metadata", VariantType.VARDICT);
            if (value != null) {
                var iter = value.iterator ();
                string key;
                Variant item;
                while (iter.next ("{sv}", out key, out item)) {
                    table[key] = item;
                }
            }

            return table;
        }
    }

    public MprisClient (PlayerIface player, MprisIface root, DbusPropIface prop) {
        Object (player: player, root: root, prop: prop);
    }
}

/**
 * We need to probe the dbus daemon directly, hence this interface
 */
[DBus (name="org.freedesktop.DBus")]
public interface DBusImpl : Object {
    public abstract async string[] list_names () throws GLib.Error;
    public signal void name_owner_changed (string name, string old_owner, string new_owner);
}

/**
 * Vala dbus property notifications are not working. Manually probe property changes.
 */
[DBus (name="org.freedesktop.DBus.Properties")]
public interface DbusPropIface : Object {
    public signal void properties_changed (string iface, HashTable<string,Variant> changed, string[] invalid);

    /* The proxies cache properties, and Position is never announced, so some have to be asked for */
    [DBus (name = "Get")]
    public abstract async Variant get_value (string iface, string property) throws GLib.Error;
    [DBus (name = "Set")]
    public abstract async void set_value (string iface, string property, Variant value) throws GLib.Error;
}

/**
 * Represents the base org.mpris.MediaPlayer2 spec
 */
[DBus (name="org.mpris.MediaPlayer2")]
public interface MprisIface : Object {
    public abstract async void raise () throws GLib.Error;
}

/**
 * Interface for the org.mpris.MediaPlayer2.Player spec
 */
[DBus (name="org.mpris.MediaPlayer2.Player")]
public interface PlayerIface : Object {
    public abstract async void next () throws GLib.Error;
    public abstract async void previous () throws GLib.Error;
    public abstract async void pause () throws GLib.Error;
    public abstract async void play_pause () throws GLib.Error;
    public abstract async void set_position (ObjectPath track_id, int64 position) throws GLib.Error;
    public signal void seeked (int64 position);
}

}
