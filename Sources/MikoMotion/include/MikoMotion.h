#ifndef MIKO_MOTION_H
#define MIKO_MOTION_H

// Units are display points and seconds. Direction is +1 for right, -1 for left.
typedef struct {
    double lean, velocity;
} MikoSway;

void miko_sway_step(MikoSway *sway, double dx, int direction, double dt, double side);

#endif
