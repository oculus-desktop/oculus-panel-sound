/*
 * SPDX-License-Identifier: GPL-2.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

/**
 * The playback streams of applications, so that each media player can have its own volume.
 *
 * Streams are matched to players by name: players in a Flatpak reach the bus through a proxy, so process ids don't.
 */
public class Sound.Services.AppStreams : Object {
    private class Stream {
        public string[] names;
        public PulseAudio.CVolume volume;
        public bool mute;
    }

    private static AppStreams? instance = null;

    public static unowned AppStreams get_default () {
        if (instance == null) {
            instance = new AppStreams ();
        }

        return instance;
    }

    public signal void changed ();

    private PulseAudio.GLibMainLoop loop;
    private PulseAudio.Context context;
    private Gee.HashMap<uint32, Stream> streams = new Gee.HashMap<uint32, Stream> ();
    private uint reconnect_id = 0;
    private uint changed_id = 0;

    construct {
        loop = new PulseAudio.GLibMainLoop ();
        connect_to_server ();
    }

    private void connect_to_server () {
        var properties = new PulseAudio.Proplist ();
        properties.sets (PulseAudio.Proplist.PROP_APPLICATION_NAME, "indicator-sound");
        properties.sets (PulseAudio.Proplist.PROP_APPLICATION_ID, "com.oculusdesktop.wingpanel.sound");

        context = new PulseAudio.Context (loop.get_api (), null, properties);
        context.set_state_callback (on_state_changed);

        if (context.connect (null, PulseAudio.Context.Flags.NOFAIL, null) < 0) {
            warning ("Could not connect to the sound server: %s", PulseAudio.strerror (context.errno ()));
        }
    }

    private void on_state_changed (PulseAudio.Context c) {
        switch (c.get_state ()) {
            case PulseAudio.Context.State.READY:
                c.set_subscribe_callback (on_event);
                c.subscribe (PulseAudio.Context.SubscriptionMask.SINK_INPUT);
                c.get_sink_input_info_list (on_stream_info);
                break;

            case PulseAudio.Context.State.FAILED:
            case PulseAudio.Context.State.TERMINATED:
                streams.clear ();
                queue_changed ();

                if (reconnect_id == 0) {
                    reconnect_id = Timeout.add_seconds (2, () => {
                        reconnect_id = 0;
                        connect_to_server ();
                        return Source.REMOVE;
                    });
                }
                break;

            default:
                break;
        }
    }

    private void on_event (PulseAudio.Context c, PulseAudio.Context.SubscriptionEventType type, uint32 index) {
        if ((type & PulseAudio.Context.SubscriptionEventType.TYPE_MASK) == PulseAudio.Context.SubscriptionEventType.REMOVE) {
            if (streams.unset (index)) {
                queue_changed ();
            }
        } else {
            c.get_sink_input_info (index, on_stream_info);
        }
    }

    private void on_stream_info (PulseAudio.Context c, PulseAudio.SinkInputInfo? info, int eol) {
        if (info == null) {
            return;
        }

        var stream = new Stream ();
        stream.volume = info.volume;
        stream.mute = info.mute != 0;

        string[] names = {};
        unowned var app_id = info.proplist.gets ("pipewire.access.portal.app_id");
        if (app_id != null) {
            names += app_id.down ();
            /* "com.google.Chrome" is "Chrome" on the bus */
            names += app_id.substring (app_id.last_index_of_char ('.') + 1).down ();
        }

        unowned var binary = info.proplist.gets (PulseAudio.Proplist.PROP_APPLICATION_PROCESS_BINARY);
        if (binary != null) {
            names += binary.down ();
        }

        unowned var name = info.proplist.gets (PulseAudio.Proplist.PROP_APPLICATION_NAME);
        if (name != null) {
            names += name.down ();
        }

        stream.names = names;
        streams[info.index] = stream;
        queue_changed ();
    }

    /* The server reports streams one by one: every listener is told once for a burst of them */
    private void queue_changed () {
        if (changed_id == 0) {
            changed_id = Timeout.add (50, () => {
                changed_id = 0;
                changed ();
                return Source.REMOVE;
            });
        }
    }

    private static bool matches (Stream stream, string[] ids) {
        foreach (unowned var id in ids) {
            if (id.down () in stream.names) {
                return true;
            }
        }

        return false;
    }

    /**
     * The volume (0 to 1) of the loudest matching stream, and whether all of them are muted.
     * Returns false if the application has no stream.
     */
    public bool lookup (string[] ids, out double volume, out bool mute) {
        volume = 0;
        mute = true;
        var found = false;

        foreach (var stream in streams.values) {
            if (matches (stream, ids)) {
                found = true;
                volume = double.max (volume, (double) stream.volume.max () / PulseAudio.Volume.NORM);
                mute = mute && stream.mute;
            }
        }

        return found;
    }

    public void set_volume (string[] ids, double volume) {
        var level = (PulseAudio.Volume) (volume.clamp (0, 1) * PulseAudio.Volume.NORM);
        foreach (var entry in streams.entries) {
            if (matches (entry.value, ids)) {
                /* scale () keeps the balance between the channels */
                entry.value.volume.scale (level);
                context.set_sink_input_volume (entry.key, entry.value.volume);
            }
        }
    }

    public void set_mute (string[] ids, bool mute) {
        foreach (var entry in streams.entries) {
            if (matches (entry.value, ids)) {
                entry.value.mute = mute;
                context.set_sink_input_mute (entry.key, mute);
            }
        }
    }
}
