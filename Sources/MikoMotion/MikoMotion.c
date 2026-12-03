#include "MikoMotion.h"
#include <math.h>

static double unit_phase(double value) {
    return value - floor(value);
}

// The authored 24-cell cycle covers 62.4 source pixels on a 384-pixel canvas.
static double stride_for_size(double side) {
    return side * (62.4 / 384.0);
}

static int gait_frame(double phase, int count) {
    return (int)floor(unit_phase(phase) * count + 0.500000001) % count;
}

double miko_walk_paint_offset(MikoWalk w, int cycleFrames) {
    if (w.turnTime >= 0) return 0;
    // The panel follows continuous travel. Register the sampled cell to that travel
    // so a delayed tick or rounding at a half-frame cannot move the support shoe.
    double error = (double)w.frame / cycleFrames - w.phase;
    return w.direction * (error - round(error)) * w.stride;
}

MikoWalk miko_walk_begin(double x, double left, double right, int direction, double side, int cycleFrames) {
    MikoWalk w = {0};
    w.stride = stride_for_size(side);
    w.x = fmax(left, fmin(x, right));
    w.direction = direction;
    double remaining = direction > 0 ? right - w.x : w.x - left;
    // Arrive on double support even when a stroll starts a few points from the edge.
    w.phase = unit_phase(-remaining / w.stride);
    w.frame = gait_frame(w.phase, cycleFrames);
    w.turnTime = -1;
    return w;
}

void miko_walk_step(MikoWalk *w, double dt, double speed, double left, double right,
                    double side, int cycleFrames, int turnFrames, double turnFrameSeconds) {
    w->x = fmax(left, fmin(w->x, right));
    if (right <= left) return;
    if (w->turnTime >= 0) {
        w->turnTime += dt;
        double duration = turnFrames * turnFrameSeconds;
        if (w->turnTime < duration) {
            int pivot = (int)(w->turnTime / turnFrameSeconds);
            w->frame = cycleFrames + (pivot < turnFrames ? pivot : turnFrames - 1);
            return;
        }
        dt = w->turnTime - duration;
        w->turnTime = -1;
        w->phase = 0;
        // An edge-to-edge traverse ends on the same two planted shoes.
        double span = right - left;
        w->stride = span / fmax(1, round(span / stride_for_size(side)));
    }

    double remaining = w->direction > 0 ? right - w->x : w->x - left;
    double distance = fmin(remaining, fmax(0, dt) * speed);
    w->x += w->direction * distance;
    if (distance >= remaining) {
        w->direction = -w->direction;
        w->turnTime = fmax(0, dt - remaining / speed);
        int pivot = (int)(w->turnTime / turnFrameSeconds);
        w->frame = cycleFrames + (pivot < turnFrames ? pivot : turnFrames - 1);
    } else {
        w->phase = unit_phase(w->phase + distance / w->stride);
        w->frame = gait_frame(w->phase, cycleFrames);
    }
}

void miko_sway_step(MikoSway *s, double dx, int direction, double dt, double side) {
    if (dt <= 0) return;
    // Read signed travel under the existing direction deadzone. Vertical movement and
    // a stationary cursor release the load. The shoes lag in the opposite direction.
    double target = -direction * fmin(1, fmax(0, dx * direction) / (dt * side * 1.65));
    // Exact solution of a damped spring with a constant target during this sample.
    const double decay = 8.2, frequency = 11.4;
    double delta = s->lean - target;
    double b = (s->velocity + decay * delta) / frequency;
    double envelope = exp(-decay * dt), c = cos(frequency * dt), sn = sin(frequency * dt);
    s->lean = target + envelope * (delta * c + b * sn);
    s->velocity = envelope * (s->velocity * c - (decay * b + frequency * delta) * sn);
    if (target == 0 && fabs(s->lean) < 0.008 && fabs(s->velocity) < 0.10) {
        s->lean = s->velocity = 0;
    }
}

int miko_sway_frame(MikoSway s, int neutral, int count) {
    double z = fmin(1, fmax(-1, s.lean));
    return (int)round(neutral + z * (z < 0 ? neutral : count - 1 - neutral));
}
