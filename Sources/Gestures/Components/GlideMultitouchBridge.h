#ifndef GLIDE_MULTITOUCH_BRIDGE_H
#define GLIDE_MULTITOUCH_BRIDGE_H

#include <stdbool.h>
#include <stdint.h>

typedef struct {
    int32_t identifier;
    int32_t state;
    float x;
    float y;
    float vx;
    float vy;
    float size;
    float pressure;
} GLDTouchPoint;

// Shared stationary-chord limits, in units of trackpad width.
#define GLDT_CHORD_MAX_DISPLACEMENT 0.02f
#define GLDT_CHORD_MAX_PATH 0.035f
#define GLDT_ROTATION_MIN_DURATION 0.025

typedef struct {
    uint64_t session_sequence;  // Advances on every physical landing, including below-floor sessions.
    bool leading_contact_moved;
} GLDTFrameInfo;

typedef void (*GLDTFrameCallback)(
    const GLDTouchPoint *points,
    int32_t count,
    double timestamp,
    double session_start_uptime,
    double landing_interval, // Device seconds since first contact; negative if its ID was lost.
    GLDTFrameInfo info,
    void *context
);

typedef void (*GLDTButtonStateCallback)(
    int32_t buttonState,
    double timestamp,
    void *context
);

void GLDTSetButtonStateCallback(GLDTButtonStateCallback callback, void *context);
int32_t GLDTGetLastButtonState(void);
void GLDTSetLastButtonStateForTest(int32_t state);


typedef int32_t GLDTStatus;
enum {
    GLDTStatusAvailable = 0,
    GLDTStatusInvalidCallback = 1,
    GLDTStatusFrameworkUnavailable = 2,
    GLDTStatusRequiredSymbolsUnavailable = 3,
    GLDTStatusDefaultDeviceUnavailable = 4,
    GLDTStatusStartFailed = 5
};

GLDTStatus GLDTGetAvailabilityStatus(void);
GLDTStatus GLDTGetLastStartStatus(void);
bool GLDTIsAvailable(void);

// Whether the device Glide holds is still started. A sleep/wake cycle can leave the
// handle in place while the hardware behind it has gone, and a handle acquired
// before the trackpad finishes re-enumerating never delivers a frame; either way
// this reports false and the device needs rebuilding. False also when nothing is
// started. True when the state cannot be established, so a working device is never
// torn down on a guess.
bool GLDTIsDeviceRunning(void);
bool GLDTStart(GLDTFrameCallback callback, void *context);
void GLDTStop(void);

/// Fewest simultaneous contacts a frame must carry to be forwarded to Swift.
/// Defaults to 3 — the floor for every gesture rule — which keeps one- and
/// two-finger cursor work entirely out of the app. Features that need sparser
/// contact (the corner TrackPoint reads a single finger) lower it to 1 while
/// they are enabled. Bit N of radial_mask requests stationary pinch confirmation
/// samples for N contacts. rotation_mask requests one early-motion confirmation.
/// chords enables motion history for contacts that land below the floor. Clamped to 1...32; safe to call from any thread.
void GLDTSetMinimumContactCount(int32_t count, bool discrete, uint32_t radial_mask, uint32_t rotation_mask, bool chords);

/// Notifies the bridge that Swift's discrete recognizer has finished (committed or
/// rejected) the physical session anchored at `session_start_uptime`, allowing
/// stationary confirmation forwarding to return to idle immediately.
void GLDTMarkDiscreteSessionFinished(double session_start_uptime);

/// Swift has checked the other low-contact consumers for this exact delivered
/// sample. The permission expires on a contact boundary or settings change.
void GLDTAllowSparseMotionSuppression(double session_start, double sample_timestamp);
void GLDTInvalidateSparseMotionSuppression(void);
/// Filtered contact transitions feed legacy click timing even below three fingers.
void GLDTSetLegacyEdgeMargin(bool enabled, float left, float right, float top, float bottom);

/// Notifies the bridge that a confirmed secondary 2-finger press has begun so any
/// prior pre-press dwell above 450 units never exhausts the squeeze confirmation window.
void GLDTNoteSecondaryPressOnset(double session_start_uptime);

/// Physical size of the sensor surface in millimetres, or false when the device or
/// the symbol is unavailable.
///
/// Edge margins are configured in millimetres so the same number feels the same on
/// any trackpad. Assuming a nominal size instead makes that a lie on every machine
/// whose trackpad differs — the setting silently means something else.
bool GLDTGetSurfaceDimensions(double *width_mm, double *height_mm);

/// Whether the active multitouch device advertises Force Touch pressure support.
bool GLDTDeviceSupportsForce(void);

/// Whether the active multitouch device is built-in (used to gate the provisional
/// built-in Apple Force Touch secondary-route hardware pressure profile).
bool GLDTDeviceIsBuiltIn(void);

/// Whether the active multitouch device is eligible for the calibrated built-in
/// Apple Force Touch secondary-route hardware pressure crossing.
bool GLDTDeviceSupportsCalibratedSecondaryForce(void);

/// Returns the active multitouch device's family ID (`MTDeviceGetFamilyID`),
/// or 0 when unavailable.
int32_t GLDTGetActiveDeviceFamilyID(void);

/// Returns the active multitouch device's IORegistry Multitouch ID (`MTDeviceGetDeviceID`),
/// or 0 when unavailable, so `HapticEngine` can target the matching pad's actuator.
uint64_t GLDTGetActiveDeviceID(void);

/// Offline test harness hooks used exclusively by `--test-discrete-gestures` to
/// replay real 96-byte `MTTouch` frames through the production `contact_frame_callback`.
/// Fails safely if a live hardware device is currently started.
bool GLDTTestAttach(
    GLDTFrameCallback callback,
    void *context,
    bool supports_force,
    bool is_built_in,
    int32_t family_id,
    double width_mm,
    double height_mm
);
void GLDTTestInjectFrame(const GLDTouchPoint *points, int32_t count, double timestamp);
void GLDTTestDetach(void);
#include <CoreFoundation/CoreFoundation.h>

/// Sets macOS system gesture properties directly in the kernel event status driver
/// via NXOpenEventStatus / IOConnectSetCFProperties. This takes effect immediately
/// without requiring a Dock restart or user logout.
bool GLDTSetSystemGestureProperties(CFDictionaryRef properties);
bool GLDTSetSystemGestureProperty(const char *key, int value);

/// Controls hardware force response (pressure threshold) and Taptic system actuations.
/// Disabling silences the native physical click sound/vibration so Glide can deliver
/// clean synthesized haptics without hardware double-crunch.
void GLDTSetClickFeedbackMask(uint32_t mask);
bool GLDTSetSystemResponseEnabled(bool enabled);
bool GLDTGetSystemResponseEnabled(void);
void GLDTSimulateTouchStatesForTest(const int32_t *states, int32_t count, int32_t buttonState);

#endif
