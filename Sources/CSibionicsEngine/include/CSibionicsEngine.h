#ifndef CSIBIONICS_ENGINE_H
#define CSIBIONICS_ENGINE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define SIB_V116A_CONTEXT_SIZE 0x9ac
#define SIB_V116A_CONTEXT_ALLOC (SIB_V116A_CONTEXT_SIZE + 16)
#define SIB_V116A_SNAPSHOT_SIZE 2504 /* 12 + SIB_V116A_CONTEXT_SIZE + 16 */

#define SIB_V115G_CLIP_SIZE 0x4e4
#define SIB_V115G_ADJUSTMENT_SIZE 0x400
#define SIB_V115G_CALIBRATION_SIZE 0x4c
#define SIB_V115G_MAX_SNAPSHOT_SIZE 4096

typedef struct {
    float calibrated_mmol;
    float chemical_mmol;
    float sensor_state_compensation_mmol;
    int32_t quality_flags;
    float factory_sensitivity;
    float active_sensitivity;
    int32_t sensor_age_minutes;
    int32_t family;
} SibionicsSensorObservationC;

typedef struct {
    uint8_t context[SIB_V116A_CONTEXT_ALLOC];
    float decoded_sensitivity;
    float held_calibration_offset_mmol;
    int64_t last_stage_esa_bits;
    bool has_stage_state;
    bool has_observation;
    SibionicsSensorObservationC latest_observation;
    bool has_chemical_signal;
    float latest_chemical_mmol;
    int32_t latest_quality_flags;
} SibionicsV116AState;

typedef struct {
    /* Scalar core fields */
    float decoded_sensitivity;
    float sensitivity;
    float last_ig;
    float ig;
    float calibration_compensation;

    /* AbnormalJudgment + CurrentJudgment */
    float abnormal_flags[15];
    int32_t abnormal_zero_streak;
    float cj_last_current;
    int32_t cj_abnormal_flag;
    float cj_previous[2];
    float cj_variance;
    int32_t cj_last_abnormal_flag;
    float cj_max_current;

    /* CurrentCorrection */
    float corr_sensitivity;
    float corr_last_s;
    int32_t corr_s_flag;
    float corr_previous2;
    float corr_previous1;
    float corr_current;

    /* Kalman */
    float kalman_state;
    float kalman_previous;
    float kalman_p_minus;
    float kalman_gain;
    float kalman_mn;
    float kalman_pn;
    float kalman_ec;

    /* Temperature */
    float temp_buffer[10];
    float temp_last;
    float temp_average;
    float temp_sum_average;
    float temp_running_average;

    /* Filters: 5 stages x (y[3], x[2]) */
    float filter_y[5][3];
    float filter_x[5][2];

    /* Clip state */
    uint8_t clip[SIB_V115G_CLIP_SIZE];
    uint8_t adjustment[SIB_V115G_ADJUSTMENT_SIZE];
    uint8_t calibration[SIB_V115G_CALIBRATION_SIZE];

    /* ESA & Deconvolution */
    float esa_buffer[5];
    float deconv_buffer[30];

    /* Running temp stats */
    int32_t temp_up_count;
    int32_t temp_down_count;
    float temp_up_sum;
    float temp_down_sum;

    /* Held stage observation state */
    float held_base;
    float held_esa_compensation;
    bool has_stage_state;

    bool has_observation;
    SibionicsSensorObservationC latest_observation;
    bool has_chemical_signal;
    float latest_chemical_mmol;
    int32_t latest_quality_flags;
} SibionicsV115GState;

/* V116A (Sibionics 2 / Split / EU / Hematonix) */
void sib_v116a_init(SibionicsV116AState *st, float decoded_sensitivity);
void sib_v116a_configure(SibionicsV116AState *st, float decoded_sensitivity);
void sib_v116a_reset(SibionicsV116AState *st);
bool sib_v116a_process(SibionicsV116AState *st, float raw_mmol, float temp_c, int32_t index, float *out_display_mmol);
size_t sib_v116a_snapshot(const SibionicsV116AState *st, uint8_t *out_buf, size_t max_len);
bool sib_v116a_restore(SibionicsV116AState *st, float decoded_sensitivity, const uint8_t *buf, size_t len);
uint64_t sib_v116a_state_hash(const SibionicsV116AState *st);

/* V115G (Sibionics GS1 CN / Legacy) */
void sib_v115g_init(SibionicsV115GState *st, float decoded_sensitivity);
void sib_v115g_configure(SibionicsV115GState *st, float decoded_sensitivity);
void sib_v115g_reset(SibionicsV115GState *st);
bool sib_v115g_process(SibionicsV115GState *st, float raw_mmol, float temp_c, int32_t index, float *out_display_mmol);
size_t sib_v115g_snapshot(const SibionicsV115GState *st, uint8_t *out_buf, size_t max_len);
bool sib_v115g_restore(SibionicsV115GState *st, float decoded_sensitivity, const uint8_t *buf, size_t len);

#ifdef __cplusplus
}
#endif

#endif /* CSIBIONICS_ENGINE_H */
