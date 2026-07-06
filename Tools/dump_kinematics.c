/*
 * dump_kinematics.c — golden-oracle generator for StrokeKinematicsParityTests.
 *
 * Ports the firmware easing functions (tempo_trainer.ino) verbatim and prints a
 * CSV of (fn, release, phase, value). The Swift port is asserted against this
 * C-derived output so float-math transcription errors are caught.
 *
 * Build & run:  cc -O0 Tools/dump_kinematics.c -o /tmp/dk && /tmp/dk
 */
#include <stdio.h>
#include <math.h>

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

static float easeInOut(float ph) { return 0.5f - 0.5f * cosf(ph * (float)M_PI); }
static float easeOut(float ph)   { return sinf(ph * (float)M_PI / 2.0f); }
static float dropEase(float ph, float release01) {
    float pendular = 1.0f - cosf(ph * (float)M_PI / 2.0f);
    float lag      = ph * ph * ph * ph;
    return pendular + (lag - pendular) * release01;
}

int main(void) {
    printf("fn,release,phase,value\n");
    for (int i = 0; i <= 10; i++) {
        float ph = i / 10.0f;
        printf("easeInOut,0,%.4f,%.7f\n", ph, easeInOut(ph));
        printf("easeOut,0,%.4f,%.7f\n", ph, easeOut(ph));
    }
    float releases[3] = { 0.0f, 0.55f, 1.0f };
    for (int r = 0; r < 3; r++) {
        for (int i = 0; i <= 10; i++) {
            float ph = i / 10.0f;
            printf("dropEase,%.2f,%.4f,%.7f\n", releases[r], ph, dropEase(ph, releases[r]));
        }
    }
    return 0;
}
