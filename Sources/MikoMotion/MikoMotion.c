#include "MikoMotion.h"
#include <math.h>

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
