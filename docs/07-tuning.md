[← Back to manual](../USAGE.md)

# Tuning & precision controls

**Preferences → Tuning** provides three calibrated presets (**Relaxed**, **Balanced**, **Precise**) that adjust tracking parameters simultaneously. Fine-tuning is available via individual sliders, with numeric metrics accessible under **Advanced**.

### Recognition
- **Sensitivity:** Travel distance required before a swipe registers. Lower values yield faster response times; higher values require more deliberate movement.
- **Diagonal strictness:** Angle threshold for horizontal and vertical swipes. Higher strictness establishes dead zones along diagonal vectors, ensuring clean separation between directional swipes.

### Accident Protection
The **protection level** slider coordinates multiple validation checks: finger spread tolerance (distinguishing pinches from parallel swipes), movement coherence across contacts, and frame analysis delays prior to direction locking.

### Swipe Speed
Applies to gestures configured with distinct Slow or Fast speed triggers. Two threshold sliders govern classification boundaries for deliberate glides and quick flicks. Two calculation engines are available:
- **Simple:** Evaluates overall average velocity for predictable classification.
- **Classic:** Evaluates peak velocity, acceleration curves, and timing dynamics.

### Repeating Gestures
For continuous gestures (see [Smart filters & conditions](02-filters-and-conditions.md)), this setting adjusts the rate at which repeated actions fire as fingers continue moving.

### Click & Force Depth

Pick three, four or five fingers to adjust click firmness and force-click depth independently. A normal click fires on release. Holding past the configured hold duration cancels the pending click. A matching force click supersedes the normal click for the same press.

### Haptics and Surface Feel

Select a finger count from one through five to see the supported gestures. A rule’s pattern and intensity take priority over the settings for that finger count and gesture, then the action category. Automatic force clicks use the configured depth. The default intensity is 40%. For clicks and swipes with a build-up, pressure or travel controls the approach to the final hit.

**Preferences → Surface Feel** enables continuous textures. Choose one-finger cursor movement, two-finger scrolling or both. Texture sound has its own switch and volume. Leave Surface Feel off to keep discrete feedback only.

### Trackpad Regions
- **Edge margins:** Establish border zones along each edge (0 to 20%, configured independently) where touches are excluded from gesture processing. This provides palm and thumb rejection. A **live visual preview** displays touch coordinates in real time: green denotes active tracking, while orange indicates an excluded margin.
- **Corner Width** and **Corner Height** independently set the horizontal and vertical reach of single-finger Tap, Hold, Click and Force Click. Each slider ranges from 5% to 30% and defaults to 15% (2.25% of the pad per corner). The preview outlines these corners in purple. Hold is the first choice for a new one-finger binding. With Tap to Click enabled, a corner Tap can also click the item under the pointer.
- **Multi-Finger Force Click Zones** control the reach of each edge independently for two or more fingers. The default is 35% along each axis.

---
[← Previous: TrackPoint](06-trackpoint.md) · [Back to manual](../USAGE.md) · [Next: General preferences →](08-general-preferences.md)
