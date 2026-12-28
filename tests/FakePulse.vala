// The test's side of fakepulse.c

namespace Fake {
    [CCode (cname = "fake_take_calls")]
    extern string take_calls ();
    [CCode (cname = "fake_fail_requests")]
    extern void fail_requests (bool fail);
    [CCode (cname = "fake_hold_operations")]
    extern void hold_operations (bool hold);
    [CCode (cname = "fake_server")]
    extern void server (string sink, string source);
    [CCode (cname = "fake_card")]
    extern void card (uint32 index, string name, string description, string? form_factor, string? icon,
                      string active_profile);
    [CCode (cname = "fake_port")]
    extern void port (uint32 card, string name, string description, bool input, bool available, uint32 priority,
                      string profiles, string? form_factor = null, string? icon = null);
    [CCode (cname = "fake_sink")]
    extern void sink (uint32 index, string name, uint32 card, string? port, bool mute, int percent, int channels = 2,
                      bool running = false);
    [CCode (cname = "fake_source")]
    extern void source (uint32 index, string name, uint32 card, string? port, bool mute, int percent,
                        bool running = false, bool monitor = false);
    [CCode (cname = "fake_sink_input")]
    extern void sink_input (uint32 index, string name, string props, int percent, bool mute, int channels = 2);
    [CCode (cname = "fake_source_output")]
    extern void source_output (uint32 index, string props);
    [CCode (cname = "fake_restore_entry")]
    extern void restore_entry (string name);
    [CCode (cname = "fake_event")]
    extern void event (int facility, int type, uint32 index);
    [CCode (cname = "fake_context_state")]
    extern void context_state (int state);
    [CCode (cname = "fake_sound_delay")]
    extern void sound_delay (int milliseconds);
    [CCode (cname = "fake_finish_sound")]
    extern void finish_sound ();
    [CCode (cname = "fake_record_level")]
    extern void record_level (float value, int mode = 0);
    [CCode (cname = "fake_record_suspend")]
    extern void record_suspend ();
}
