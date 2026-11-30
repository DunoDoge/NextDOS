// SPDX-License-Identifier: GPL-2.0-or-later
// NextDOS: public API of the DOSBox Staging embed layer for the NAPI bridge.

#pragma once

#include <cstdint>

struct NativeResourceManager;

namespace nextdos {

// Must be called once from the NAPI module with the JS resource manager
// before host_start(), so the resource tree can be deployed from rawfile.
void init_resource_manager(NativeResourceManager* mgr);

// Control -------------------------------------------------------------------

// Spawns the emulator thread and runs the DOSBox module init chain
// (config -> modules -> GUI -> mapper -> shell) on it. Blocks the calling
// behaviour is asynchronous; returns immediately after spawning.
//
// `conf_path` must point to a generated dosbox-staging config file.
// Returns 0 on success, -1 if the thread could not be started or the
// emulator is already running.
int  host_start(const char* conf_path);

// Requests a clean shutdown (same path as the guest 'exit' command) and
// joins the emulator thread. Safe to call when not running.
void host_stop();

// Full re-initialization: stop + start with the same config file.
void host_restart();

void host_pause();   // engine pause FSM (fade-out + parked CPU)
void host_resume();

bool host_is_paused();

// Video ---------------------------------------------------------------------

// Copies the latest published frame (BGRA, XRGB8888 little-endian) into
// `dst`. Returns false when nothing has been published yet.
bool video_get_frame(uint8_t* dst, int dst_capacity, int* width_out,
                     int* height_out, uint32_t* seq_out);

// Size and seq of the latest published frame without copying pixels; lets
// the NAPI layer size its reusable frame buffer before fetching.
bool video_get_frame_info(int* width_out, int* height_out, uint32_t* seq_out);

// Sequence number of the latest published frame (0 = nothing yet); a
// zero-copy poll so the frame loop can skip video_get_frame() while the
// guest screen is static.
uint32_t video_get_frame_seq();

// Sets the host canvas size (in pixels) used for draw-rect computation.
void video_set_canvas_size(int width, int height);

// Input ---------------------------------------------------------------------

// `key_code` is a HarmonyOS @ohos.multimodalInput.keyCode value.
// Modifier flags are also delivered as separate key events by the caller;
// passing them here only annotates the synthesized SDL event.
// A down for a scancode already held is dropped (host auto-repeat
// collapses; the engine's typematic is the only repeat source) and a
// up always passes, so one record of held scancodes backs the two
// functions below.
void input_inject_key(int key_code, bool key_down, bool shift, bool ctrl,
                      bool alt);

// Releases every key injected down through input_inject_key by pushing
// one synthetic key-up per held scancode onto the event queue. The
// engine thread consumes them on its normal dispatch path, disarming
// the typematic of a key stuck held by a lost platform key-up; breaks
// for keys the guest does not hold are harmless there.
void input_release_all();

// Drops the held-scancode record without pushing events: the engine is
// being restarted or stopped, and its fresh keyboard state must not be
// shadowed by stale injection records.
void input_clear_down_state();

// Mouse actions: 0 = move (absolute + optional relative deltas),
// 1 = button (button index 1=left 2=right 3=middle), 2 = wheel (delta_y).
// Coordinates are expressed in *frame pixel* space (0..frame_width-1); the
// layer maps them into the host canvas space the engine expects.
void input_inject_mouse(int action, int button, float x, float y,
                        float rel_x, float rel_y);

} // namespace nextdos

// Implemented in ohos_gui.cpp. Wakes the engine's event loop after
// video_set_canvas_size() so the draw rect and the mouse layout are
// recomputed immediately instead of at the next video mode change; a
// no-op while the gui layer has no event id registered (engine not
// running, or already shut down).
void ohos_notify_canvas_changed();

// Implemented in ohos_input.cpp. Snapshot of the engine mouse layout: the
// draw rect in host canvas space plus the guest render size in frame
// pixels. Callers map injected frame-pixel positions into canvas space as
// offset + pos * draw / render, and overlay-render into the draw rect;
// valid is false until the first viewport update after boot.
void ohos_get_mouse_layout(float& offset_x, float& offset_y, float& draw_w,
                           float& draw_h, int& render_w, int& render_h,
                           bool& valid);
