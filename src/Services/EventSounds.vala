/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

/* canberra waits for the sound server to open and to take each sound, so it is used from a thread of its own */
public class Sound.Services.EventSounds : Object {
    private AsyncQueue<string> queue = new AsyncQueue<string> ();

    public EventSounds (Canberra.Context context) {
        unowned var ca_context = context;
        var sounds = queue;
        new Thread<void> ("sound-events", () => {
            ca_context.open ();
            while (true) {
                var event = sounds.pop ();
                Canberra.Proplist props;
                Canberra.Proplist.create (out props);
                props.sets (Canberra.PROP_CANBERRA_CACHE_CONTROL, "volatile");
                props.sets (Canberra.PROP_EVENT_ID, event);
                ca_context.play_full (0, props);
            }
        });
    }

    public void play (string event) {
        /* One still waiting to be heard is enough */
        if (queue.length () <= 0) {
            queue.push (event);
        }
    }
}
