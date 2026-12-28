/**
 * ActionMode:
 * @NONE: block action
 * @NORMAL: allow action when in window mode, e.g. when the focus is in an application window
 * @OVERVIEW: allow action while the overview is active
 * @LOCK_SCREEN: allow action when the screen is locked, e.g. when the screen shield is shown
 * @UNLOCK_SCREEN: allow action in the unlock dialog
 * @LOGIN_SCREEN: allow action in the login screen
 * @SYSTEM_MODAL: allow action when a system modal dialog (e.g. authentification or session dialogs) is open
 * @LOOKING_GLASS: allow action in looking glass
 * @POPUP: allow action while a shell menu is open
 */
[Flags]
public enum Sound.ActionMode {
    NONE = 0,
    NORMAL = 1 << 0,
    OVERVIEW = 1 << 1,
    LOCK_SCREEN = 1 << 2,
    UNLOCK_SCREEN = 1 << 3,
    LOGIN_SCREEN = 1 << 4,
    SYSTEM_MODAL = 1 << 5,
    LOOKING_GLASS = 1 << 6,
    POPUP = 1 << 7,
}

[Flags]
public enum Sound.Meta.KeyBindingFlags {
    NONE = 0,
    PER_WINDOW = 1 << 0,
    BUILTIN = 1 << 1,
    IS_REVERSED = 1 << 2,
    NON_MASKABLE = 1 << 3,
    IGNORE_AUTOREPEAT = 1 << 4,
}

public struct Sound.Accelerator {
    public string name;
    public ActionMode mode_flags;
    public Meta.KeyBindingFlags grab_flags;
}

[DBus (name = "org.gnome.Shell")]
public interface Sound.ShellKeyGrabber : GLib.Object {
    public signal void accelerator_activated (uint action, GLib.HashTable<string, GLib.Variant> parameters_dict);

    public abstract async bool ungrab_accelerators (uint[] actions) throws GLib.DBusError, GLib.IOError;
    [DBus (name = "ShowOSD")]
    public abstract void show_osd (GLib.HashTable<string, GLib.Variant> parameters_dict) throws GLib.DBusError, GLib.IOError;
}

namespace Sound {
    /* Written out by hand: Vala generates C that does not compile for an async method taking an array of structs */
    public async uint[] grab_accelerators (ShellKeyGrabber shell, Accelerator[] accelerators) throws GLib.Error {
        var list = new VariantBuilder (new VariantType ("a(suu)"));
        foreach (unowned var accelerator in accelerators) {
            list.add ("(suu)", accelerator.name, (uint) accelerator.mode_flags, (uint) accelerator.grab_flags);
        }

        var reply = yield ((DBusProxy) shell).call (
            "GrabAccelerators", new Variant.tuple ({ list.end () }), DBusCallFlags.NONE, -1, null);

        uint[] ids = {};
        foreach (var id in reply.get_child_value (0)) {
            ids += id.get_uint32 ();
        }

        return ids;
    }
}
