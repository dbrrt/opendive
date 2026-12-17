#pragma once

#include <stdbool.h>
#include <stdint.h>

// Keep these values aligned with the action tags in src/main.zig.
enum {
    OD_OPEN_APP = 1,
    OD_OPEN_FOLDER = 2,
    OD_SCROLL = 3,
    OD_CLICK = 4,
    OD_PRESS = 5,
    OD_TYPE = 6,
    OD_LABEL = 7,
};

// AppKit entry. Returns only after the user quits.
void opendive_run(void);

// UI hooks called from Zig. All of them must run on the main thread.
void opendive_set_status(const char *utf8);
void opendive_set_busy(bool busy);

// Copy the strings before returning. Input actions wait until the previously
// focused app is frontmost, then post Quartz events. `arg1` is a ticket the
// completion callback returns unchanged.
void opendive_perform(int action, int32_t arg0, int32_t arg1, const char *text, const char *ok_status);

// Screen controls from the app that was in front before the bar. Coordinates
// are accessibility points: origin at the top left of the primary display.
typedef struct {
    double x, y, width, height;
    int32_t index;
    int32_t _pad;
    char name[128];
    char role[16];
} OdControl;

// kind 0: number the window. kind 1: the caller already stored a point label.
// Activates the previous app, then reads. Calls opendive_controls_ready.
int32_t opendive_previous_pid(void);
void opendive_activate_previous(void);
void opendive_focus_bar(void);
void opendive_clear_field(void);
void opendive_collect(int kind);
void opendive_hide_badges(void);
void opendive_place_badges(const int32_t *indexes, const int32_t *numbers, int32_t count);
// Ask before activating one retained control. Allow is never the default button.
void opendive_review(int32_t index, int32_t number, const char *name, const char *role);
void opendive_show_marker(double x, double y, double width, double height, const char *text);
// Copy the primary display to the clipboard. Sets the status when it finishes.
void opendive_copy_screenshot(void);
// Print the focused app's controls and exit. Used by `opendive --controls`.
void opendive_dump_controls(void);

// Implemented in Zig.
void opendive_ask_claude(const char *user_text);
void opendive_toggle_listen(void);
void opendive_set_listening(bool on);
void opendive_set_field(const char *utf8);
void opendive_confirm(const char *title, const char *detail);

void opendive_on_submit(const char *utf8);
void opendive_note_done(int action, int32_t arg0, int32_t arg1, bool ok);
void opendive_agent_result(int code, const char *json);
void opendive_confirm_result(bool allowed);
void opendive_controls_ready(int kind, int code, const OdControl *controls, int32_t count);
void opendive_numbers_expired(void);
