#include "GlideMultitouchBridge.h"

#include <dlfcn.h>
#include <math.h>
#include <pthread.h>
#include <stddef.h>
#include <time.h>
#include <string.h>

typedef void *MTDeviceRef;

typedef struct {
    float x;
    float y;
} MTPoint;

typedef struct {
    MTPoint position;
    MTPoint velocity;
} MTVector;

// This compatibility layout is deliberately contained in this bridge. The
// Swift runtime sees only GLDTouchPoint and can disable this provider if the
// framework or ABI is unavailable on a future macOS release.
typedef struct {
    int32_t frame;
    int32_t padding;
    double timestamp;
    int32_t identifier;
    int32_t state;
    int32_t finger_id;
    int32_t hand_id;
    MTVector normalized;
    float size;
    float pressure;
    float angle;
    float major_axis;
    float minor_axis;
    MTVector millimeters;
    int32_t zero2[2];
    float unknown;
} MTTouch;

_Static_assert(sizeof(MTTouch) == 96, "MTTouch stride must remain 96 bytes");
_Static_assert(offsetof(MTTouch, pressure) == 52, "MTTouch.pressure must remain at byte offset 52");

typedef int (*MTContactCallback)(MTDeviceRef, MTTouch *, int32_t, double, int32_t);
typedef MTDeviceRef (*MTDeviceCreateDefaultFunction)(void);
typedef void (*MTRegisterContactFrameCallbackFunction)(MTDeviceRef, MTContactCallback);
typedef void (*MTUnregisterContactFrameCallbackFunction)(MTDeviceRef, MTContactCallback);
typedef void (*MTDeviceStartFunction)(MTDeviceRef, int32_t);
typedef void (*MTDeviceStopFunction)(MTDeviceRef);
typedef void (*MTDeviceReleaseFunction)(MTDeviceRef);
typedef bool (*MTDeviceIsRunningFunction)(MTDeviceRef);
/// `int MTDeviceGetSensorSurfaceDimensions(MTDeviceRef, int32_t *w, int32_t *h)`.
/// Reports hundredths of a millimetre; a built-in trackpad answers e.g. 15780 x 9780.
typedef int32_t (*MTDeviceGetSurfaceDimensionsFunction)(MTDeviceRef, int32_t *, int32_t *);
typedef int32_t (*MTDeviceSupportsForceFunction)(MTDeviceRef);
typedef int32_t (*MTDeviceIsBuiltInFunction)(MTDeviceRef);
typedef int32_t (*MTDeviceGetFamilyIDFunction)(MTDeviceRef, int32_t *);
typedef int32_t (*MTDeviceGetDeviceIDFunction)(MTDeviceRef, uint64_t *);

// Measured built-in Apple Force Touch trackpad family validated against live
// MTRegisterForceCentroidCallback correlation (r = 0.99970) on macOS arm64.
// Unmeasured built-in or external families stay on native-stage-only Force Click (M6).
static const int32_t kCalibratedBuiltInForceFamilyID = 0x72;

static const char *framework_path =
    "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport";

static int test_device_sentinel_storage = 0;
static MTDeviceRef const test_device_sentinel = (MTDeviceRef)&test_device_sentinel_storage;

static pthread_mutex_t state_lock = PTHREAD_MUTEX_INITIALIZER;
static void *framework_handle = NULL;
static MTDeviceRef device = NULL;
static GLDTFrameCallback client_callback = NULL;
static void *client_context = NULL;
static MTUnregisterContactFrameCallbackFunction unregister_callback = NULL;
static MTDeviceStopFunction stop_device = NULL;
static MTDeviceReleaseFunction release_device = NULL;
static MTDeviceIsRunningFunction device_is_running = NULL;
static MTDeviceGetSurfaceDimensionsFunction get_surface_dimensions = NULL;
static bool device_supports_force = false;
static bool device_is_built_in = false;
static int32_t active_family_id = 0;
static uint64_t active_device_id = 0;
static bool test_surface_override = false;
static double test_surface_width_mm = 0.0;
static double test_surface_height_mm = 0.0;
static float cached_vertical_scale = 0.625f;
static int32_t test_frame_counter = 0;

typedef void (*MTButtonCallback)(MTDeviceRef, int32_t, double);
typedef void (*MTRegisterButtonStateCallbackFunction)(MTDeviceRef, MTButtonCallback);
typedef void (*MTUnregisterButtonStateCallbackFunction)(MTDeviceRef, MTButtonCallback);

static MTRegisterButtonStateCallbackFunction register_button_callback = NULL;
static MTUnregisterButtonStateCallbackFunction unregister_button_callback = NULL;
static GLDTButtonStateCallback client_button_callback = NULL;
static void *client_button_context = NULL;
static int32_t last_button_state = 0;


typedef bool (*MTDeviceGetSystemForceResponseEnabledFunction)(MTDeviceRef);
typedef void (*MTDeviceSetSystemForceResponseEnabledFunction)(MTDeviceRef, bool);
typedef void *(*MTDeviceGetMTActuatorFunction)(MTDeviceRef);
typedef bool (*MTActuatorGetSystemActuationsEnabledFunction)(void *);
typedef void (*MTActuatorSetSystemActuationsEnabledFunction)(void *, bool);

static MTDeviceGetSystemForceResponseEnabledFunction get_force_response_fn = NULL;
static MTDeviceSetSystemForceResponseEnabledFunction set_force_response_fn = NULL;
static MTDeviceGetMTActuatorFunction get_actuator_fn = NULL;
static MTActuatorGetSystemActuationsEnabledFunction get_actuations_enabled_fn = NULL;
static MTActuatorSetSystemActuationsEnabledFunction set_actuations_enabled_fn = NULL;
// Only the active input device can be muted. The response lock serializes
// hardware changes with detach so a late callback cannot use a released pad.
// Never call driver functions under the frame processing lock.
static pthread_mutex_t response_lock = PTHREAD_MUTEX_INITIALIZER;
static MTDeviceRef response_device = NULL;
static void *response_actuator = NULL;
static bool original_response = true;
static bool original_actuations = true;
static bool hardware_silenced_for_gesture = false;
static bool desired_system_response_enabled = true;
static int32_t current_active_contacts = 0;
static uint32_t click_feedback_mask = 0;

static void set_silenced_locked(bool muted) {
    if (muted == hardware_silenced_for_gesture || !response_device) return;
    hardware_silenced_for_gesture = muted;
    if (response_device == test_device_sentinel) return;
    if (response_actuator && get_actuations_enabled_fn && set_actuations_enabled_fn) {
        set_actuations_enabled_fn(response_actuator, !muted && original_actuations);
    }
    if (get_force_response_fn && set_force_response_fn) {
        set_force_response_fn(response_device, !muted && original_response);
    }
}

static void bind_response_device(MTDeviceRef pad, bool supports_force) {
    pthread_mutex_lock(&response_lock);
    set_silenced_locked(false);
    response_device = pad;
    response_actuator = NULL;
    current_active_contacts = 0;
    last_button_state = 0;
    desired_system_response_enabled = true;
    if (pad && pad != test_device_sentinel && supports_force) {
        response_actuator = get_actuator_fn ? get_actuator_fn(pad) : NULL;
        original_response = !get_force_response_fn || get_force_response_fn(pad);
        original_actuations = !response_actuator || !get_actuations_enabled_fn
            || get_actuations_enabled_fn(response_actuator);
    } else if (!supports_force) {
        response_device = NULL;
    }
    pthread_mutex_unlock(&response_lock);
}

static void refresh_response_locked(void) {
    bool assigned = current_active_contacts >= 3 && current_active_contacts <= 5
        && (click_feedback_mask & (1u << current_active_contacts));
    bool held = last_button_state != 0 && current_active_contacts > 0 && hardware_silenced_for_gesture;
    set_silenced_locked(!desired_system_response_enabled || assigned || held);
}

void GLDTSetClickFeedbackMask(uint32_t mask) {
    pthread_mutex_lock(&response_lock);
    click_feedback_mask = mask;
    refresh_response_locked();
    pthread_mutex_unlock(&response_lock);
}

static void internal_button_state_callback(MTDeviceRef cb_device, int32_t buttonState, double timestamp) {
    pthread_mutex_lock(&state_lock);
    if (device == NULL || cb_device != device) {
        pthread_mutex_unlock(&state_lock);
        return;
    }
    GLDTButtonStateCallback cb = client_button_callback;
    void *ctx = client_button_context;
    pthread_mutex_unlock(&state_lock);

    pthread_mutex_lock(&response_lock);
    if (cb_device == response_device) {
        last_button_state = buttonState;
        refresh_response_locked();
    }
    pthread_mutex_unlock(&response_lock);

    if (cb != NULL) {
        cb(buttonState, timestamp, ctx);
    }
}

static bool forwarding_gesture = false;
static double last_forwarded_timestamp = 0;
static int32_t last_forwarded_active_count = 0;
static int32_t last_forwarded_identifiers[32];
static float last_forwarded_x[32];
static float last_forwarded_y[32];
static float last_forwarded_force_sum = 0;
static double force_elevated_start_timestamp = 0.0;
static float pinch_initial_radius = 0.0f;
static float last_forwarded_pinch_radius = 0.0f;
static bool last_radial_qualified = false;
static int32_t pinch_confirm_forwarded = 0;
static int32_t force_confirm_forwarded = 0;
static double finished_discrete_session_uptime = 0.0;
static GLDTStatus last_start_status = GLDTStatusStartFailed;
// Three contacts is the legacy gesture floor. Low-finger bindings, TrackPoint,
// Edge Controls and Surface Feel can request a lower floor.
static int32_t minimum_contact_count = 3;
static bool discrete_enabled = false;
static uint32_t pinch_count_mask = 0;
static uint32_t rotation_count_mask = 0;
static double rotation_start_timestamp = 0;
static bool rotation_confirmation_pending = false;
static bool chords_enabled = false;
static GLDTFrameInfo chord_frame_info;
typedef struct {
    int32_t id;
    float origin_x, origin_y, last_x, last_y, travel;
} LeadingContact;
static LeadingContact leading_contacts[5];
static int32_t leading_count = 0;
static bool sparse_consumers_idle = false;
static bool edge_margin_enabled = false;
static float edge_min_x, edge_max_x, edge_min_y, edge_max_y;
// Once any active contact frame in a physical session has been forwarded to Swift
// (whether discrete or legacy 3+ finger), its final all-up (count == 0) must also
// reach Swift so staggered lifts (e.g. 3->2->0) always close the session cleanly (#5).
static bool forwarded_session_open = false;
// Track the physical session even below the forwarding floor. Enabling a rule
// halfway through a contact must not turn the next movement into a new down.
static double session_start_uptime = 0;
static double session_start_timestamp = 0;
static double last_all_up_uptime = 0;
// Monotonically growing landing ID set for up to five fingers across all
// forwarding floors. Supports 0->2, 1->2, 0->3, 1->3, 2->3, and 1->2->3 while
// latching invalid until true all-up on ID loss/replacement, premature drop, or >5.
static int32_t landing_ids[5];
static int32_t landing_id_count = 0;
static int32_t landing_peak_count = 0;
static bool landing_valid = false;


// MultitouchSupport can deliver substantially faster than the app can display or act on.
// A 60 Hz ceiling preserves one update per display frame and prevents raw input from
// flooding Swift's main actor. Contact-count changes and the final release always pass.
static const double gesture_frame_interval = 1.0 / 60.0;
// Stationary contacts fluctuate slightly even when the fingers are resting. Compare
// against the last delivered positions so genuine slow movement still accumulates.
static const float gesture_position_delta = 0.0015f;

// One- and two-contact frames are shared with TrackPoint, which integrates a
// direction continuously. Individual Swift consumers can stop dispatching
// rejected motion without reducing the rate seen by an active driver.
//
// The ceiling matters more than it looks: capping at 60 Hz against a trackpad that
// reports at ~82 Hz beats down to 41 Hz, because every second frame lands inside the
// interval and is dropped. That is fine for gesture matching and visibly steppy for
// a pointing stick. Well under the hardware period, so no frame is ever skipped, and
// the gesture path keeps its own ceiling untouched.
static const double sparse_frame_interval = 1.0 / 240.0;
static const float sparse_position_delta = 0.0004f;

static bool contacts_moved_meaningfully(
    const int32_t *identifiers,
    const float *x,
    const float *y,
    int32_t active_count,
    float minimum_position_delta
) {
    if (active_count != last_forwarded_active_count) {
        return true;
    }
    for (int32_t current_index = 0; current_index < active_count; current_index++) {
        int32_t previous_index = -1;
        for (int32_t candidate = 0; candidate < last_forwarded_active_count; candidate++) {
            if (last_forwarded_identifiers[candidate] == identifiers[current_index]) {
                previous_index = candidate;
                break;
            }
        }
        if (previous_index < 0 ||
            fabsf(x[current_index] - last_forwarded_x[previous_index]) >= minimum_position_delta ||
            fabsf(y[current_index] - last_forwarded_y[previous_index]) >= minimum_position_delta) {
            return true;
        }
    }
    return false;
}

static bool in_edge_margin(float x, float y) {
    return x < edge_min_x || x > edge_max_x || y < edge_min_y || y > edge_max_y;
}

// Called only for one or two unchanged IDs. Keep Swift's filtered touch
// counts, lift time and first-seen times accurate for a later legacy click.
static bool sparse_edge_membership_changed(
    const int32_t *ids, const float *x, const float *y, int32_t count
) {
    if (!edge_margin_enabled) return false;
    for (int32_t i = 0; i < count; i++) {
        int32_t prev = (ids[i] == last_forwarded_identifiers[i]) ? i : 1 - i;
        if (in_edge_margin(x[i], y[i]) != in_edge_margin(last_forwarded_x[prev], last_forwarded_y[prev])) {
            return true;
        }
    }
    return false;
}

static void remember_forwarded_contacts(
    const int32_t *identifiers,
    const float *x,
    const float *y,
    int32_t active_count
) {
    last_forwarded_active_count = active_count;
    for (int32_t index = 0; index < active_count; index++) {
        last_forwarded_identifiers[index] = identifiers[index];
        last_forwarded_x[index] = x[index];
        last_forwarded_y[index] = y[index];
    }
}

static bool resolve_symbol(void *handle, const char *name, void **result) {
    *result = dlsym(handle, name);
    return *result != NULL;
}

static float sanitize_contact_pressure(float value) {
    return (isfinite(value) && value >= 0.0f && value <= 50000.0f) ? value : 0.0f;
}

static bool ids_unique_small(const int32_t *ids, int32_t count) {
    for (int32_t i = 0; i < count; i++) {
        for (int32_t j = i + 1; j < count; j++) {
            if (ids[i] == ids[j]) return false;
        }
    }
    return true;
}

static bool ids_contain_all(
    const int32_t *haystack,
    int32_t haystack_count,
    const int32_t *needles,
    int32_t needle_count
) {
    for (int32_t i = 0; i < needle_count; i++) {
        bool found = false;
        for (int32_t j = 0; j < haystack_count; j++) {
            if (haystack[j] == needles[i]) {
                found = true;
                break;
            }
        }
        if (!found) return false;
    }
    return true;
}

static float mean_physical_radius(
    const float *x,
    const float *y,
    int32_t count,
    float vertical_scale
) {
    if (count < 2) return 0.0f;
    float sum_x = 0.0f;
    float sum_y = 0.0f;
    for (int32_t i = 0; i < count; i++) {
        sum_x += x[i];
        sum_y += y[i] * vertical_scale;
    }
    float cx = sum_x / (float)count;
    float cy = sum_y / (float)count;
    float sum_r = 0.0f;
    for (int32_t i = 0; i < count; i++) {
        float dx = x[i] - cx;
        float dy = y[i] * vertical_scale - cy;
        sum_r += hypotf(dx, dy);
    }
    return sum_r / (float)count;
}

static void reset_forwarding_state_locked(void) {
    sparse_consumers_idle = false;
    forwarding_gesture = false;
    last_forwarded_timestamp = 0;
    last_forwarded_active_count = 0;
    last_forwarded_force_sum = 0.0f;
    force_elevated_start_timestamp = 0.0;
    pinch_initial_radius = 0.0f;
    last_forwarded_pinch_radius = 0.0f;
    last_radial_qualified = false;
    pinch_confirm_forwarded = 0;
    force_confirm_forwarded = 0;
}

static void reset_session_state_locked(void) {
    forwarded_session_open = false;
    session_start_uptime = 0;
    session_start_timestamp = 0;
    last_all_up_uptime = 0;
    finished_discrete_session_uptime = 0.0;
    landing_id_count = 0;
    landing_peak_count = 0;
    landing_valid = false;
}

// Keep only the contacts first seen below the forwarding floor. Follow those
// IDs across the handoff so motion split across that boundary also counts.
// A disqualified stroke needs no more position work until the next landing.
static void track_leading_contacts(const int32_t *ids, const float *x, const float *y,
                                   int32_t count, bool enrolling, float vertical_scale) {
    // A lifted ID may be recycled for a new tip while other anchors remain.
    for (int32_t j = leading_count - 1; j >= 0; j--) {
        if (!ids_contain_all(ids, count, &leading_contacts[j].id, 1)) {
            leading_contacts[j] = leading_contacts[--leading_count];
        }
    }
    for (int32_t i = 0; i < count; i++) {
        int32_t j = 0;
        while (j < leading_count && leading_contacts[j].id != ids[i]) j++;
        if (j == leading_count && (!enrolling || leading_count == 5)) continue;
        if (!(x[i] >= 0 && x[i] <= 1 && y[i] >= 0 && y[i] <= 1)) {
            chord_frame_info.leading_contact_moved = true;
            leading_count = 0;
            return;
        }
        float py = y[i] * vertical_scale;
        if (j == leading_count) {
            leading_contacts[leading_count++] = (LeadingContact){ids[i], x[i], py, x[i], py, 0};
            continue;
        }
        LeadingContact *finger = &leading_contacts[j];
        finger->travel += hypotf(x[i] - finger->last_x, py - finger->last_y);
        finger->last_x = x[i];
        finger->last_y = py;
        if (finger->travel > GLDT_CHORD_MAX_PATH ||
            hypotf(x[i] - finger->origin_x, py - finger->origin_y) > GLDT_CHORD_MAX_DISPLACEMENT) {
            chord_frame_info.leading_contact_moved = true;
            leading_count = 0;
            return;
        }
    }
}

static int contact_frame_callback(
    MTDeviceRef callback_device,
    MTTouch *touches,
    int32_t count,
    double timestamp,
    int32_t frame
) {
    (void)frame;

    if (count < 0 || count > 32 || (count > 0 && touches == NULL)) {
        return 0;
    }

    int32_t active_count = 0;
    int32_t touch_contact_count = 0;
    int32_t active_identifiers[32];
    float active_x[32];
    float active_y[32];
    float active_force_sum = 0.0f;
    for (int32_t index = 0; index < count; index++) {
        int32_t st = touches[index].state;
        if (st >= 1 && st <= 4) {
            touch_contact_count++;
        }
        if (st == 3 || st == 4) {
            active_identifiers[active_count] = touches[index].identifier;
            active_x[active_count] = touches[index].normalized.position.x;
            active_y[active_count] = touches[index].normalized.position.y;
            active_force_sum += sanitize_contact_pressure(touches[index].pressure);
            active_count++;
        }
    }

    pthread_mutex_lock(&response_lock);
    if (callback_device == response_device && touch_contact_count != current_active_contacts) {
        current_active_contacts = touch_contact_count;
        if (touch_contact_count == 0) last_button_state = 0;
        refresh_response_locked();
    }
    pthread_mutex_unlock(&response_lock);

    pthread_mutex_lock(&state_lock);
    if (callback_device != device || client_callback == NULL) {
        pthread_mutex_unlock(&state_lock);
        return 0;
    }
    bool supports_force = device_supports_force;
    bool calibrated_secondary_force = supports_force && device_is_built_in && active_family_id == kCalibratedBuiltInForceFamilyID;
    float vertical_scale = cached_vertical_scale;
    if (active_count > 0 && session_start_uptime == 0) {
        double received = (double)clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e9;
        // HID dates pressure at acquisition. If the device reports host uptime,
        // preserve it instead of dating the down at callback delivery. Devices
        // with a different epoch use a host anchor plus sensor elapsed time.
        session_start_uptime = timestamp > last_all_up_uptime && timestamp <= received && received - timestamp <= 0.100
            ? timestamp : received;
        session_start_timestamp = timestamp;
        chord_frame_info.session_sequence++;
        chord_frame_info.leading_contact_moved = false;
        leading_count = 0;
        if (active_count >= 1 && active_count <= 5 && ids_unique_small(active_identifiers, active_count)) {
            landing_valid = true;
            landing_id_count = active_count;
            landing_peak_count = active_count;
            for (int32_t i = 0; i < active_count; i++) {
                landing_ids[i] = active_identifiers[i];
            }
        } else {
            landing_valid = false;
            landing_id_count = 0;
            landing_peak_count = active_count;
        }
    } else if (active_count > 0 && landing_valid) {
        // Track the monotonically growing ID set across all floors (1, 2, 3):
        // allows direct 0->2/0->3, 1->2, 1->3, 2->3, and 1->2->3 while latching
        // invalid until true all-up on ID loss/replacement, premature drop, or >5.
        if (active_count > 5 ||
            active_count < landing_peak_count ||
            !ids_unique_small(active_identifiers, active_count) ||
            !ids_contain_all(active_identifiers, active_count, landing_ids, landing_id_count)) {
            landing_valid = false;
        } else if (active_count > landing_peak_count) {
            landing_peak_count = active_count;
            landing_id_count = active_count;
            for (int32_t i = 0; i < active_count; i++) {
                landing_ids[i] = active_identifiers[i];
            }
        }
    }
    double start_uptime = session_start_uptime;
    double session_elapsed = (start_uptime > 0 && isfinite(timestamp) && timestamp >= session_start_timestamp)
        ? (timestamp - session_start_timestamp) : -1.0;
    double landing_interval = (active_count == 0)
        ? session_elapsed
        : ((landing_valid && session_elapsed >= 0.0) ? session_elapsed : -1.0);
    if (active_count == 0 && start_uptime > 0) {
        double received = (double)clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e9;
        last_all_up_uptime = isfinite(session_elapsed) && session_elapsed >= 0.0
            ? fmin(received, start_uptime + session_elapsed) : received;
        session_start_uptime = 0;
        session_start_timestamp = 0;
        landing_id_count = 0;
        landing_peak_count = 0;
        landing_valid = false;
    }
    GLDTFrameCallback callback = client_callback;
    void *context = client_context;
    bool should_forward = false;
    int32_t minimum_contacts = minimum_contact_count;
    bool hidden_landing = !forwarded_session_open && active_count < minimum_contacts;
    if (chords_enabled && !chord_frame_info.leading_contact_moved && active_count > 0 &&
        (hidden_landing || leading_count > 0)) {
        track_leading_contacts(active_identifiers, active_x, active_y, active_count, hidden_landing, vertical_scale);
    }
    GLDTFrameInfo frame_info = chord_frame_info;
    if (active_count >= minimum_contacts) {
        // Below the gesture floor nothing is being matched, so the sparse limits
        // apply; at three or more contacts the gesture pipeline's own gating is
        // preserved exactly, keeping frame-counted rules (candidate_frames) intact.
        bool sparse = active_count < 3;
        double minimum_frame_interval = sparse ? sparse_frame_interval : gesture_frame_interval;
        float minimum_position_delta = sparse ? sparse_position_delta : gesture_position_delta;

        bool started = !forwarding_gesture;
        bool contact_count_changed = active_count != last_forwarded_active_count;
        // ID replacement is a contact boundary for TrackPoint and discrete gestures too.
        bool contact_id_changed = false;
        if (!started && !contact_count_changed && active_count >= 1 && active_count <= 5) {
            contact_id_changed = !ids_contain_all(
                last_forwarded_identifiers,
                last_forwarded_active_count,
                active_identifiers,
                active_count
            );
        }
        bool boundary = started || contact_count_changed || contact_id_changed;
        bool session_finished = (start_uptime > 0.0 && finished_discrete_session_uptime == start_uptime);
        if (boundary) {
            sparse_consumers_idle = false;
        } else if (sparse && sparse_consumers_idle && (!discrete_enabled || session_finished) &&
                   !sparse_edge_membership_changed(active_identifiers, active_x, active_y, active_count)) {
            // Only interior motion can stop. Continuous 3F gestures and every
            // contact boundary retain their original cadence and ownership.
            pthread_mutex_unlock(&state_lock);
            return 0;
        }
        bool track_radius = !session_finished && active_count <= 5 && (pinch_count_mask & (1u << active_count));
        float current_radius = track_radius
            ? mean_physical_radius(active_x, active_y, active_count, vertical_scale)
            : 0.0f;
        if (boundary) {
            rotation_start_timestamp = timestamp;
            rotation_confirmation_pending = false;
            pinch_initial_radius = current_radius;
            last_forwarded_pinch_radius = current_radius;
            last_radial_qualified = false;
            force_elevated_start_timestamp = 0.0;
            pinch_confirm_forwarded = 0;
            force_confirm_forwarded = 0;
        }

        bool interval_elapsed =
            last_forwarded_timestamp <= 0.0 ||
            timestamp < last_forwarded_timestamp ||
            timestamp - last_forwarded_timestamp >= minimum_frame_interval;
        bool moved = contacts_moved_meaningfully(
            active_identifiers,
            active_x,
            active_y,
            active_count,
            minimum_position_delta
        );
        forwarding_gesture = true;

        // Forward rising force AND a bounded stream of real stationary sensor ticks
        // near/above the secondary Force Click threshold. Comparing against the last
        // forwarded force (`active_force_sum >= last_forwarded_force_sum + 0.5f`) inside
        // the bounded 1.6s squeeze window handles both direct and interrupted crossings
        // (e.g. 621 -> 619x10 -> 620x8) without starving Swift, while staying silent once
        // confirmed/finished or past the press deadline (H4).
        int32_t max_confirm_frames = sparse ? 6 : 4;
        bool force_changed = false;
        bool force_rose = false;
        bool force_confirm = false;
        if (discrete_enabled && !session_finished && active_count == 2 && calibrated_secondary_force) {
            bool force_elevated = active_force_sum >= 450.0f;
            if (!force_elevated) {
                force_confirm_forwarded = 0;
                force_elevated_start_timestamp = 0.0;
            } else if (force_elevated_start_timestamp <= 0.0) {
                force_elevated_start_timestamp = timestamp;
            }
            bool within_press_window = force_elevated
                && isfinite(timestamp)
                && timestamp >= force_elevated_start_timestamp
                && (timestamp - force_elevated_start_timestamp) <= 1.6;
            force_changed =
                (active_force_sum >= 80.0f || last_forwarded_force_sum >= 80.0f) &&
                fabsf(active_force_sum - last_forwarded_force_sum) >= 15.0f;
            force_rose = within_press_window && (active_force_sum >= last_forwarded_force_sum + 0.5f);
            force_confirm = within_press_window && (force_confirm_forwarded < max_confirm_frames);
        }

        // Match Swift's exact radial trigger predicate (`abs(log(r/r0)) >= 0.20` AND
        // `abs(r - r0) >= 0.018`) AND re-arm confirmation on any meaningful contact motion
        // (`moved`), so both hovering below threshold (`0.18315 -> 0.18330`) and re-centering
        // after an asymmetric move (`0.27/0.65 -> 0.31/0.69`) receive full confirmation ticks (H4).
        bool radial_qualifies = false;
        bool radial_entered = false;
        bool radial_confirm = false;
        if (track_radius && pinch_initial_radius >= 0.015f) {
            float radial_delta = fabsf(current_radius - pinch_initial_radius);
            if (current_radius > 0.0005f) {
                float log_scale = fabsf(logf(current_radius / pinch_initial_radius));
                radial_qualifies = isfinite(log_scale) && log_scale >= 0.20f && radial_delta >= 0.018f;
            }
            if (!radial_qualifies) {
                pinch_confirm_forwarded = 0;
                last_radial_qualified = false;
            } else {
                radial_entered = !last_radial_qualified;
                radial_confirm = (pinch_confirm_forwarded < max_confirm_frames);
            }
        }

        bool rotation_confirm = false;
        if (!boundary && !session_finished && active_count <= 3 && (rotation_count_mask & (1u << active_count))) {
            if (timestamp - rotation_start_timestamp < GLDT_ROTATION_MIN_DURATION) {
                if (moved) rotation_confirmation_pending = true;
            } else {
                rotation_confirm = rotation_confirmation_pending;
            }
        }
        should_forward = boundary || (interval_elapsed && (
            moved || force_changed || force_rose || force_confirm || radial_entered || radial_confirm || rotation_confirm
        ));
        if (should_forward) {
            if (rotation_confirm) rotation_confirmation_pending = false;
            if (!boundary) {
                if (moved || force_changed) {
                    force_confirm_forwarded = 0;
                    // A genuine rising press surge (e.g. 460 -> 700 after long pre-press dwell)
                    // starts a fresh confirmation window (#3).
                    if (force_changed && active_force_sum > last_forwarded_force_sum &&
                        active_count == 2 && calibrated_secondary_force && active_force_sum >= 450.0f) {
                        force_elevated_start_timestamp = timestamp;
                    }
                } else if (force_rose) {
                    force_confirm_forwarded = 0;
                } else if (force_confirm) {
                    force_confirm_forwarded++;
                }
                if (radial_entered || moved) {
                    pinch_confirm_forwarded = 0;
                } else if (radial_qualifies && radial_confirm) {
                    pinch_confirm_forwarded++;
                } else if (!radial_qualifies) {
                    pinch_confirm_forwarded = 0;
                }
            }
            last_radial_qualified = radial_qualifies;
            last_forwarded_timestamp = timestamp;
            last_forwarded_force_sum = (active_count == 2 && supports_force) ? active_force_sum : 0.0f;
            last_forwarded_pinch_radius = current_radius;
            remember_forwarded_contacts(
                active_identifiers,
                active_x,
                active_y,
                active_count
            );
        }
    } else if (forwarding_gesture) {
        reset_forwarding_state_locked();
        should_forward = true;
    }
    if (active_count == 0) {
        should_forward = should_forward || forwarded_session_open;
        forwarded_session_open = false;
        finished_discrete_session_uptime = 0.0;
        last_forwarded_force_sum = 0.0f;
        force_elevated_start_timestamp = 0.0;
        pinch_initial_radius = 0.0f;
        last_forwarded_pinch_radius = 0.0f;
        last_radial_qualified = false;
        pinch_confirm_forwarded = 0;
        force_confirm_forwarded = 0;
    } else if (should_forward) {
        forwarded_session_open = true;
    }
    pthread_mutex_unlock(&state_lock);

    if (callback != NULL && should_forward) {
        GLDTouchPoint points[32];
        int32_t output_index = 0;
        for (int32_t index = 0; index < count; index++) {
            if (touches[index].state != 3 && touches[index].state != 4) {
                continue;
            }
            points[output_index].identifier = touches[index].identifier;
            points[output_index].state = touches[index].state;
            points[output_index].x = touches[index].normalized.position.x;
            points[output_index].y = touches[index].normalized.position.y;
            points[output_index].vx = touches[index].normalized.velocity.x;
            points[output_index].vy = touches[index].normalized.velocity.y;
            points[output_index].size = touches[index].size;
            points[output_index].pressure = supports_force ? sanitize_contact_pressure(touches[index].pressure) : 0.0f;
            output_index++;
        }
        callback(points, output_index, timestamp, start_uptime, landing_interval, frame_info, context);
    }
    return 0;
}

GLDTStatus GLDTGetAvailabilityStatus(void) {
    void *handle = dlopen(framework_path, RTLD_LAZY | RTLD_LOCAL);
    if (handle == NULL) {
        return GLDTStatusFrameworkUnavailable;
    }
    bool available =
        dlsym(handle, "MTDeviceCreateDefault") != NULL &&
        dlsym(handle, "MTRegisterContactFrameCallback") != NULL &&
        dlsym(handle, "MTDeviceStart") != NULL &&
        dlsym(handle, "MTDeviceStop") != NULL;
    dlclose(handle);
    return available ? GLDTStatusAvailable : GLDTStatusRequiredSymbolsUnavailable;
}

GLDTStatus GLDTGetLastStartStatus(void) {
    pthread_mutex_lock(&state_lock);
    GLDTStatus status = last_start_status;
    pthread_mutex_unlock(&state_lock);
    return status;
}

bool GLDTIsAvailable(void) {
    return GLDTGetAvailabilityStatus() == GLDTStatusAvailable;
}

bool GLDTIsDeviceRunning(void) {
    pthread_mutex_lock(&state_lock);
    MTDeviceRef current_device = device;
    MTDeviceIsRunningFunction current_is_running = device_is_running;
    pthread_mutex_unlock(&state_lock);

    if (current_device == NULL) {
        return false;
    }
    // No predicate to ask means no grounds to tear a working device down, so the
    // caller is told everything is fine. MTDeviceIsAlive is deliberately not
    // consulted as a second opinion: measured on macOS 27, it reports false even
    // for a device that is delivering frames, so it says nothing about health.
    if (current_is_running == NULL) {
        return true;
    }
    return current_is_running(current_device);
}

void GLDTSetMinimumContactCount(int32_t count, bool discrete, uint32_t radial_mask, uint32_t rotation_mask, bool chords) {
    if (count < 1) {
        count = 1;
    } else if (count > 32) {
        count = 32;
    }
    pthread_mutex_lock(&state_lock);
    sparse_consumers_idle = false;
    discrete_enabled = discrete;
    pinch_count_mask = radial_mask;
    rotation_count_mask = rotation_mask;
    chords_enabled = chords;
    if (minimum_contact_count != count) {
        minimum_contact_count = count;
        // Refresh the sample baseline, but keep an open stream open: the
        // next frame may be its only terminal after the floor changes.
        last_forwarded_timestamp = 0;
        last_forwarded_active_count = 0;
        last_forwarded_force_sum = 0.0f;
        force_elevated_start_timestamp = 0.0;
        pinch_confirm_forwarded = 0;
        force_confirm_forwarded = 0;
    }
    pthread_mutex_unlock(&state_lock);
}

void GLDTMarkDiscreteSessionFinished(double session_start_uptime_val) {
    pthread_mutex_lock(&state_lock);
    if (session_start_uptime > 0.0 && session_start_uptime == session_start_uptime_val) {
        finished_discrete_session_uptime = session_start_uptime_val;
        leading_count = 0;
    }
    pthread_mutex_unlock(&state_lock);
}

void GLDTAllowSparseMotionSuppression(double session_start, double sample_timestamp) {
    pthread_mutex_lock(&state_lock);
    if (session_start > 0 && session_start == session_start_uptime &&
        last_forwarded_timestamp == sample_timestamp &&
        (last_forwarded_active_count == 1 || last_forwarded_active_count == 2)) {
        sparse_consumers_idle = true;
    }
    pthread_mutex_unlock(&state_lock);
}

void GLDTSetLegacyEdgeMargin(bool enabled, float left, float right, float top, float bottom) {
    pthread_mutex_lock(&state_lock);
    edge_margin_enabled = enabled;
    edge_min_x = left;
    edge_max_x = 1.0f - right;
    edge_min_y = bottom;
    edge_max_y = 1.0f - top;
    sparse_consumers_idle = false;
    pthread_mutex_unlock(&state_lock);
}

void GLDTInvalidateSparseMotionSuppression(void) {
    pthread_mutex_lock(&state_lock);
    sparse_consumers_idle = false;
    pthread_mutex_unlock(&state_lock);
}

void GLDTNoteSecondaryPressOnset(double session_start_uptime_val) {
    pthread_mutex_lock(&state_lock);
    if (session_start_uptime > 0.0 && session_start_uptime == session_start_uptime_val) {
        force_elevated_start_timestamp = 0.0;
        force_confirm_forwarded = 0;
    }
    pthread_mutex_unlock(&state_lock);
}

bool GLDTStart(GLDTFrameCallback callback, void *context) {
    if (callback == NULL) {
        pthread_mutex_lock(&state_lock);
        last_start_status = GLDTStatusInvalidCallback;
        pthread_mutex_unlock(&state_lock);
        return false;
    }

    pthread_mutex_lock(&state_lock);
    if (device != NULL) {
        client_callback = callback;
        client_context = context;
        reset_forwarding_state_locked();
        last_start_status = GLDTStatusAvailable;
        pthread_mutex_unlock(&state_lock);
        return true;
    }
    pthread_mutex_unlock(&state_lock);

    // GLDTStop keeps the handle open on purpose (see the note there), so reuse
    // it rather than stacking a dlopen refcount on every sleep/wake cycle.
    pthread_mutex_lock(&state_lock);
    void *handle = framework_handle;
    pthread_mutex_unlock(&state_lock);

    // Only a handle opened by *this* call may be closed on the failure paths
    // below; a reused one is still referenced by framework_handle.
    bool opened_here = false;
    if (handle == NULL) {
        handle = dlopen(framework_path, RTLD_LAZY | RTLD_LOCAL);
        opened_here = handle != NULL;
    }
    if (handle == NULL) {
        pthread_mutex_lock(&state_lock);
        last_start_status = GLDTStatusFrameworkUnavailable;
        pthread_mutex_unlock(&state_lock);
        return false;
    }

    MTDeviceCreateDefaultFunction create_device = NULL;
    MTRegisterContactFrameCallbackFunction register_callback = NULL;
    MTDeviceStartFunction start_device = NULL;
    MTUnregisterContactFrameCallbackFunction resolved_unregister = NULL;
    MTDeviceStopFunction resolved_stop = NULL;
    MTDeviceReleaseFunction resolved_release = NULL;

    bool resolved =
        resolve_symbol(handle, "MTDeviceCreateDefault", (void **)&create_device) &&
        resolve_symbol(handle, "MTRegisterContactFrameCallback", (void **)&register_callback) &&
        resolve_symbol(handle, "MTDeviceStart", (void **)&start_device) &&
        resolve_symbol(handle, "MTDeviceStop", (void **)&resolved_stop);
    resolve_symbol(handle, "MTUnregisterContactFrameCallback", (void **)&resolved_unregister);
    resolve_symbol(handle, "MTDeviceRelease", (void **)&resolved_release);
    MTDeviceIsRunningFunction resolved_is_running = NULL;
    resolve_symbol(handle, "MTDeviceIsRunning", (void **)&resolved_is_running);
    // Optional: without it, callers fall back to a nominal trackpad size.
    MTDeviceGetSurfaceDimensionsFunction resolved_dimensions = NULL;
    resolve_symbol(handle, "MTDeviceGetSensorSurfaceDimensions", (void **)&resolved_dimensions);
    MTDeviceSupportsForceFunction resolved_supports_force = NULL;
    resolve_symbol(handle, "MTDeviceSupportsForce", (void **)&resolved_supports_force);
    MTDeviceIsBuiltInFunction resolved_is_built_in = NULL;
    resolve_symbol(handle, "MTDeviceIsBuiltIn", (void **)&resolved_is_built_in);
    MTDeviceGetFamilyIDFunction resolved_get_family_id = NULL;
    resolve_symbol(handle, "MTDeviceGetFamilyID", (void **)&resolved_get_family_id);
    MTDeviceGetDeviceIDFunction resolved_get_device_id = NULL;
    resolve_symbol(handle, "MTDeviceGetDeviceID", (void **)&resolved_get_device_id);

    // Optional force response & actuator symbols
    resolve_symbol(handle, "MTDeviceGetSystemForceResponseEnabled", (void **)&get_force_response_fn);
    resolve_symbol(handle, "MTDeviceSetSystemForceResponseEnabled", (void **)&set_force_response_fn);
    resolve_symbol(handle, "MTDeviceGetMTActuator", (void **)&get_actuator_fn);
    resolve_symbol(handle, "MTActuatorGetSystemActuationsEnabled", (void **)&get_actuations_enabled_fn);
    resolve_symbol(handle, "MTActuatorSetSystemActuationsEnabled", (void **)&set_actuations_enabled_fn);

    // Optional hardware button state callback symbols
    resolve_symbol(handle, "MTRegisterButtonStateCallback", (void **)&register_button_callback);
    resolve_symbol(handle, "MTUnregisterButtonStateCallback", (void **)&unregister_button_callback);

    if (!resolved) {
        if (opened_here) dlclose(handle);
        pthread_mutex_lock(&state_lock);
        last_start_status = GLDTStatusRequiredSymbolsUnavailable;
        pthread_mutex_unlock(&state_lock);
        return false;
    }

    MTDeviceRef created_device = create_device();
    if (created_device == NULL) {
        if (opened_here) dlclose(handle);
        pthread_mutex_lock(&state_lock);
        last_start_status = GLDTStatusDefaultDeviceUnavailable;
        pthread_mutex_unlock(&state_lock);
        return false;
    }

    bool supports_force = resolved_supports_force != NULL && resolved_supports_force(created_device) != 0;
    bool built_in = resolved_is_built_in != NULL && resolved_is_built_in(created_device) != 0;
    int32_t family_id = 0;
    if (resolved_get_family_id != NULL && resolved_get_family_id(created_device, &family_id) != 0) {
        family_id = 0;
    }
    uint64_t device_id = 0;
    if (resolved_get_device_id != NULL && resolved_get_device_id(created_device, &device_id) != 0) {
        device_id = 0;
    }
    float v_scale = 0.625f;
    if (resolved_dimensions != NULL) {
        int32_t raw_w = 0, raw_h = 0;
        if (resolved_dimensions(created_device, &raw_w, &raw_h) == 0 && raw_w > 0 && raw_h > 0) {
            float ratio = (float)raw_h / (float)raw_w;
            if (ratio < 0.4f) ratio = 0.4f;
            if (ratio > 1.0f) ratio = 1.0f;
            v_scale = ratio;
        }
    }

    pthread_mutex_lock(&state_lock);
    framework_handle = handle;
    device = created_device;
    client_callback = callback;
    client_context = context;
    test_surface_override = false;
    cached_vertical_scale = v_scale;
    reset_forwarding_state_locked();
    reset_session_state_locked();
    unregister_callback = resolved_unregister;
    stop_device = resolved_stop;
    release_device = resolved_release;
    device_is_running = resolved_is_running;
    get_surface_dimensions = resolved_dimensions;
    device_supports_force = supports_force;
    device_is_built_in = built_in;
    active_family_id = family_id;
    active_device_id = device_id;
    last_start_status = GLDTStatusAvailable;
    pthread_mutex_unlock(&state_lock);

    bind_response_device(created_device, supports_force);
    register_callback(created_device, contact_frame_callback);
    if (register_button_callback != NULL) {
        register_button_callback(created_device, internal_button_state_callback);
    }
    start_device(created_device, 0);

    return true;
}




bool GLDTGetSurfaceDimensions(double *width_mm, double *height_mm) {
    if (width_mm == NULL || height_mm == NULL) return false;

    pthread_mutex_lock(&state_lock);
    if (test_surface_override && test_surface_width_mm > 0.0 && test_surface_height_mm > 0.0) {
        *width_mm = test_surface_width_mm;
        *height_mm = test_surface_height_mm;
        pthread_mutex_unlock(&state_lock);
        return true;
    }
    MTDeviceRef current_device = device;
    MTDeviceGetSurfaceDimensionsFunction current_get = get_surface_dimensions;
    pthread_mutex_unlock(&state_lock);

    if (current_device == NULL || current_device == test_device_sentinel || current_get == NULL) return false;

    int32_t raw_width = 0;
    int32_t raw_height = 0;
    if (current_get(current_device, &raw_width, &raw_height) != 0) return false;
    if (raw_width <= 0 || raw_height <= 0) return false;

    // Hundredths of a millimetre.
    *width_mm = (double)raw_width / 100.0;
    *height_mm = (double)raw_height / 100.0;
    return true;
}

bool GLDTDeviceSupportsForce(void) {
    pthread_mutex_lock(&state_lock);
    bool supported = device != NULL && device_supports_force;
    pthread_mutex_unlock(&state_lock);
    return supported;
}

bool GLDTDeviceIsBuiltIn(void) {
    pthread_mutex_lock(&state_lock);
    bool built_in = device != NULL && device_is_built_in;
    pthread_mutex_unlock(&state_lock);
    return built_in;
}

bool GLDTDeviceSupportsCalibratedSecondaryForce(void) {
    pthread_mutex_lock(&state_lock);
    bool supported = device != NULL
        && device_supports_force
        && device_is_built_in
        && active_family_id == kCalibratedBuiltInForceFamilyID;
    pthread_mutex_unlock(&state_lock);
    return supported;
}

int32_t GLDTGetActiveDeviceFamilyID(void) {
    pthread_mutex_lock(&state_lock);
    int32_t fam = device != NULL ? active_family_id : 0;
    pthread_mutex_unlock(&state_lock);
    return fam;
}

uint64_t GLDTGetActiveDeviceID(void) {
    pthread_mutex_lock(&state_lock);
    uint64_t id = (device != NULL && device != test_device_sentinel) ? active_device_id : 0;
    pthread_mutex_unlock(&state_lock);
    return id;
}

void GLDTStop(void) {
    pthread_mutex_lock(&state_lock);
    MTDeviceRef current_device = device;
    MTUnregisterContactFrameCallbackFunction current_unregister = unregister_callback;
    MTDeviceStopFunction current_stop = stop_device;
    MTDeviceReleaseFunction current_release = release_device;

    client_callback = NULL;
    client_context = NULL;
    test_surface_override = false;
    test_surface_width_mm = 0.0;
    test_surface_height_mm = 0.0;
    cached_vertical_scale = 0.625f;
    reset_session_state_locked();
    reset_forwarding_state_locked();
    device = NULL;
    device_supports_force = false;
    device_is_built_in = false;
    active_family_id = 0;
    active_device_id = 0;
    unregister_callback = NULL;
    stop_device = NULL;
    release_device = NULL;
    device_is_running = NULL;
    pthread_mutex_unlock(&state_lock);

    if (current_device != NULL && current_device != test_device_sentinel) {
        if (current_unregister != NULL) {
            current_unregister(current_device, contact_frame_callback);
        }
        if (unregister_button_callback != NULL) {
            unregister_button_callback(current_device, internal_button_state_callback);
        }
        bind_response_device(NULL, false);
        if (current_stop != NULL) {
            current_stop(current_device);
        }
        if (current_release != NULL) {
            current_release(current_device);
        }
    }

    // `framework_handle` is deliberately kept, and dlclose is deliberately not
    // called. MTUnregisterContactFrameCallback gives no guarantee that an
    // in-flight contact_frame_callback on the multitouch thread has returned, so
    // unmapping the framework here could pull the code out from under a running
    // callback. Glide starts and stops the bridge on every sleep/wake cycle, so
    // that window is hit routinely. A retained handle costs one mapping for the
    // life of the process; GLDTStart reuses it on the next start.
}

bool GLDTTestAttach(
    GLDTFrameCallback callback,
    void *context,
    bool supports_force,
    bool is_built_in,
    int32_t family_id,
    double width_mm,
    double height_mm
) {
    if (callback == NULL) return false;
    pthread_mutex_lock(&state_lock);
    if (device != NULL && device != test_device_sentinel) {
        pthread_mutex_unlock(&state_lock);
        return false;
    }
    bind_response_device(test_device_sentinel, supports_force);
    device = test_device_sentinel;
    client_callback = callback;
    client_context = context;
    device_supports_force = supports_force;
    device_is_built_in = is_built_in;
    active_family_id = family_id;
    active_device_id = 0;
    if (width_mm > 0.0 && height_mm > 0.0) {
        test_surface_override = true;
        test_surface_width_mm = width_mm;
        test_surface_height_mm = height_mm;
        float ratio = (float)(height_mm / width_mm);
        if (ratio < 0.4f) ratio = 0.4f;
        if (ratio > 1.0f) ratio = 1.0f;
        cached_vertical_scale = ratio;
    } else {
        test_surface_override = false;
        test_surface_width_mm = 0.0;
        test_surface_height_mm = 0.0;
        cached_vertical_scale = 0.625f;
    }
    test_frame_counter = 0;
    reset_session_state_locked();
    reset_forwarding_state_locked();
    pthread_mutex_unlock(&state_lock);
    return true;
}

void GLDTTestInjectFrame(const GLDTouchPoint *points, int32_t count, double timestamp) {
    if (count < 0 || count > 32) return;
    MTTouch touches[32];
    for (int32_t i = 0; i < count; i++) {
        MTTouch t = {0};
        t.frame = test_frame_counter;
        t.timestamp = timestamp;
        t.identifier = points[i].identifier;
        t.state = points[i].state;
        t.normalized.position.x = points[i].x;
        t.normalized.position.y = points[i].y;
        t.normalized.velocity.x = points[i].vx;
        t.normalized.velocity.y = points[i].vy;
        t.size = points[i].size;
        t.pressure = points[i].pressure;
        touches[i] = t;
    }
    test_frame_counter++;
    contact_frame_callback(test_device_sentinel, count > 0 ? touches : NULL, count, timestamp, test_frame_counter);
}

void GLDTTestDetach(void) {
    pthread_mutex_lock(&state_lock);
    if (device == test_device_sentinel) {
        bind_response_device(NULL, false);
        device = NULL;
        client_callback = NULL;
        client_context = NULL;
        device_supports_force = false;
        device_is_built_in = false;
        active_family_id = 0;
        active_device_id = 0;
        test_surface_override = false;
        test_surface_width_mm = 0.0;
        test_surface_height_mm = 0.0;
        cached_vertical_scale = 0.625f;
        reset_session_state_locked();
        reset_forwarding_state_locked();
    }
    pthread_mutex_unlock(&state_lock);
}
void GLDTSetButtonStateCallback(GLDTButtonStateCallback callback, void *context) {
    pthread_mutex_lock(&state_lock);
    client_button_callback = callback;
    client_button_context = context;
    pthread_mutex_unlock(&state_lock);
}

int32_t GLDTGetLastButtonState(void) {
    pthread_mutex_lock(&response_lock);
    int32_t state = last_button_state;
    pthread_mutex_unlock(&response_lock);
    return state;
}

void GLDTSetLastButtonStateForTest(int32_t state) {
    pthread_mutex_lock(&response_lock);
    last_button_state = state;
    pthread_mutex_unlock(&response_lock);
}

bool GLDTSetSystemResponseEnabled(bool enabled) {
    pthread_mutex_lock(&response_lock);
    desired_system_response_enabled = enabled;
    refresh_response_locked();
    pthread_mutex_unlock(&response_lock);
    return true;
}

bool GLDTGetSystemResponseEnabled(void) {
    pthread_mutex_lock(&response_lock);
    bool enabled = !hardware_silenced_for_gesture;
    if (response_actuator && get_actuations_enabled_fn) {
        enabled = get_actuations_enabled_fn(response_actuator);
    }
    pthread_mutex_unlock(&response_lock);
    return enabled;
}

void GLDTSimulateTouchStatesForTest(const int32_t *states, int32_t count, int32_t buttonState) {
    MTTouch touches[32];
    if (count > 32) count = 32;
    for (int32_t i = 0; i < count; i++) {
        memset(&touches[i], 0, sizeof(MTTouch));
        touches[i].identifier = i + 1;
        touches[i].state = states[i];
        touches[i].normalized.position.x = 0.3f + 0.1f * (float)i;
        touches[i].normalized.position.y = 0.5f;
        touches[i].size = 1.0f;
    }
    GLDTSetLastButtonStateForTest(buttonState);
    contact_frame_callback(test_device_sentinel, touches, count, 100.0, 1);
}



// ─────────────────────────────────────────────
// MARK: - IOKit Event Status Driver Control
// ─────────────────────────────────────────────

#include <IOKit/IOKitLib.h>

typedef io_connect_t (*NXOpenEventStatusFn)(void);
typedef void (*NXCloseEventStatusFn)(io_connect_t);

static io_connect_t g_evs_handle = 0;
static pthread_mutex_t g_evs_lock = PTHREAD_MUTEX_INITIALIZER;

static io_connect_t get_evs_handle(void) {
    pthread_mutex_lock(&g_evs_lock);
    if (!g_evs_handle) {
        NXOpenEventStatusFn open_fn = (NXOpenEventStatusFn)dlsym(RTLD_DEFAULT, "NXOpenEventStatus");
        if (open_fn) {
            g_evs_handle = open_fn();
        }
    }
    io_connect_t h = g_evs_handle;
    pthread_mutex_unlock(&g_evs_lock);
    return h;
}

bool GLDTSetSystemGestureProperties(CFDictionaryRef properties) {
    if (!properties) return false;
    io_connect_t handle = get_evs_handle();
    if (!handle) return false;
    kern_return_t kr = IOConnectSetCFProperties(handle, properties);
    if (kr != KERN_SUCCESS) {
        pthread_mutex_lock(&g_evs_lock);
        NXCloseEventStatusFn close_fn = (NXCloseEventStatusFn)dlsym(RTLD_DEFAULT, "NXCloseEventStatus");
        if (close_fn && g_evs_handle) {
            close_fn(g_evs_handle);
        }
        NXOpenEventStatusFn open_fn = (NXOpenEventStatusFn)dlsym(RTLD_DEFAULT, "NXOpenEventStatus");
        g_evs_handle = open_fn ? open_fn() : 0;
        handle = g_evs_handle;
        pthread_mutex_unlock(&g_evs_lock);
        if (handle) {
            kr = IOConnectSetCFProperties(handle, properties);
        }
    }
    return kr == KERN_SUCCESS;
}

bool GLDTSetSystemGestureProperty(const char *key, int value) {
    if (!key) return false;
    CFStringRef cfKey = CFStringCreateWithCString(kCFAllocatorDefault, key, kCFStringEncodingUTF8);
    if (!cfKey) return false;
    CFNumberRef cfVal = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &value);
    if (!cfVal) {
        CFRelease(cfKey);
        return false;
    }
    CFMutableDictionaryRef dict = CFDictionaryCreateMutable(kCFAllocatorDefault, 1, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    if (!dict) {
        CFRelease(cfVal);
        CFRelease(cfKey);
        return false;
    }
    CFDictionarySetValue(dict, cfKey, cfVal);
    bool ok = GLDTSetSystemGestureProperties(dict);
    CFRelease(dict);
    CFRelease(cfVal);
    CFRelease(cfKey);
    return ok;
}
