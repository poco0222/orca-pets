#ifndef MIKO_MOTION_H
#define MIKO_MOTION_H

// Units are display points and seconds. Direction is +1 for right, -1 for left.
typedef struct {
    double x, phase, stride, turnTime;
    int direction, frame;
} MikoWalk;

MikoWalk miko_walk_begin(double x, double left, double right, int direction, double side, int cycleFrames);
double miko_walk_paint_offset(MikoWalk walk, int cycleFrames);
void miko_walk_step(MikoWalk *walk, double dt, double speed, double left, double right,
                    double side, int cycleFrames, int turnFrames, double turnFrameSeconds);

typedef struct {
    double lean, velocity;
} MikoSway;

void miko_sway_step(MikoSway *sway, double dx, int direction, double dt, double side);
int miko_sway_frame(MikoSway sway, int neutral, int count);

#endif
