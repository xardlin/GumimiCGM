/* Port of SibionicsExactV115GCore.kt from ctqvva/JugglucoNG (GPL-3.0) */
#include "CSibionicsEngine.h"
#include <math.h>
#include <string.h>

extern void sib_v115g_clip_init(uint8_t *clip_buf, uint8_t *adj_buf, uint8_t *cal_buf);
extern int32_t sib_v115g_clip_update(
    uint8_t *clip_buf, uint8_t *adj_buf, uint8_t *cal_buf,
    double adjusted, double f1, double f2, double f3, double f4, double f5,
    double tempRunningM20, double tempUpAverage, double tempDownAverage,
    double base, int32_t stageCount
);

#define V115G_DEFAULT_SENSITIVITY 1.27f
#define V115G_SNAPSHOT_MAGIC 0x53494233
#define V115G_SNAPSHOT_VERSION 3
#define V115G_PRE_OBS_VERSION 2
#define V115G_CLIP_SNAPSHOT_MAGIC 0x53434c50
#define V115G_CLIP_SNAPSHOT_VERSION 2
#define V115G_CLIP_SNAPSHOT_SIZE (20 + SIB_V115G_CLIP_SIZE + SIB_V115G_ADJUSTMENT_SIZE + SIB_V115G_CALIBRATION_SIZE)

static const float V115G_FILTER_A[5][3] = {
    { 1.0f,  1.5610181093215942f, 0.6413515210151672f },
    { 1.0f, -1.7786318063735962f, 0.8008026480674744f },
    { 1.0f, -1.9644606113433838f, 0.9650811553001404f },
    { 1.0f, -1.8226948976516724f, 0.8371816277503967f },
    { 1.0f, -1.5610181093215942f, 0.6413515210151672f }
};

static const float V115G_FILTER_B[5][3] = {
    { 0.8005924224853516f,    1.6011848449707031f,    0.8005924224853516f },
    { 0.005542720202356577f,  0.011085440404713154f,  0.005542720202356577f },
    { 0.00015515000268351287f,0.00031030000536702573f,0.00015515000268351287f },
    { 0.003621679963544011f,  0.007243359927088022f,  0.003621679963544011f },
    { 0.020083369687199593f,  0.040166739374399185f,  0.020083369687199593f }
};

static const float V115G_DECONV_COEFF[30] = {
    0.21298696100711823f, -0.015606919303536415f, -0.01163424551486969f,
    -0.008672798052430153f, -0.006465174723416567f, -0.004819491412490606f,
    -0.003592709545046091f, -0.002678199438378215f, -0.001996473176404834f,
    -0.0014882767572999f, -0.001109438482671976f, -0.0008270304533652961f,
    -0.00061650644056499f, -0.0004595680220518261f, -0.000342574407113716f,
    -0.0002553566882852465f, -0.00019033410353586078f, -0.00014185499458108097f,
    -0.00010570565791567788f, -0.00007874405855545774f, -0.00005862674879608676f,
    -0.00004360516686574556f, -0.000032373660360462964f, -0.00002395601404714398f,
    -0.00001762057945597917f, -0.000012816693015338387f, -0.000009126808436121792f,
    -0.0000062302096921484926f, -0.000003875128641084302f, -0.0000018568666746432427f
};

static inline float read_le_f32(const uint8_t *buf, int32_t offset) {
    uint32_t v = ((uint32_t)buf[offset]) | (((uint32_t)buf[offset + 1]) << 8) |
                 (((uint32_t)buf[offset + 2]) << 16) | (((uint32_t)buf[offset + 3]) << 24);
    float f;
    memcpy(&f, &v, 4);
    return f;
}

static inline int32_t read_le_i32(const uint8_t *buf, int32_t offset) {
    uint32_t v = ((uint32_t)buf[offset]) | (((uint32_t)buf[offset + 1]) << 8) |
                 (((uint32_t)buf[offset + 2]) << 16) | (((uint32_t)buf[offset + 3]) << 24);
    return (int32_t)v;
}

static inline void write_le_i32(uint8_t *buf, int32_t offset, int32_t val) {
    uint32_t v = (uint32_t)val;
    buf[offset]     = (uint8_t)(v & 0xffu);
    buf[offset + 1] = (uint8_t)((v >> 8) & 0xffu);
    buf[offset + 2] = (uint8_t)((v >> 16) & 0xffu);
    buf[offset + 3] = (uint8_t)((v >> 24) & 0xffu);
}

static inline float clip_float(const SibionicsV115GState *st, int32_t abs_off) {
    return read_le_f32(st->clip, abs_off - 0x26c);
}

static inline int32_t clip_int(const SibionicsV115GState *st, int32_t abs_off) {
    return read_le_i32(st->clip, abs_off - 0x26c);
}

static float v115g_change_sensitivity(float decoded) {
    if (decoded < 0.8f) return 1.2000000476837158f;
    if (decoded > 2.5f) return 1.4500000476837158f;
    return decoded * 0.92f;
}

static float v115g_native_round(float value) {
    if (!isfinite(value)) return NAN;
    float scaled = value * 10.0f;
    if (value >= 4.2f) scaled += 0.5f;
    int32_t trunc_i = (scaled >= 2147483647.0f) ? 2147483647 :
                      ((scaled <= -2147483648.0f) ? (-2147483647 - 1) : (int32_t)scaled);
    return (float)trunc_i / 10.0f;
}

static float v115g_kalman_update(SibionicsV115GState *st, float measurement, int32_t index) {
    if (!isfinite(measurement)) return st->kalman_state;
    if (index <= 1) {
        st->kalman_state = measurement;
        return measurement;
    }
    st->kalman_p_minus = st->kalman_ec + st->kalman_pn;
    st->kalman_gain = st->kalman_p_minus / (st->kalman_p_minus + st->kalman_mn);
    float next = st->kalman_state + st->kalman_gain * (measurement - st->kalman_state);
    st->kalman_previous = st->kalman_state;
    st->kalman_state = next;
    st->kalman_ec = st->kalman_p_minus * (1.0f - st->kalman_gain);
    return st->kalman_state;
}

static float v115g_temp_update(SibionicsV115GState *st, float temperatureC, float value, int32_t indexMinusOne) {
    float temperature = temperatureC;
    float input = value;
    if (temperature >= 42.0f) temperature = st->temp_last;
    float old1 = st->temp_buffer[1];
    float old9 = st->temp_buffer[9];
    double total = (double)old1 + (double)old9 + (double)temperature;
    for (int offset = 2; offset <= 8; offset++) total += (double)st->temp_buffer[offset];
    float avg = (float)(total / 10.0);
    if (indexMinusOne < 9) avg = temperature;
    st->temp_buffer[0] = old1;
    for (int offset = 1; offset <= 8; offset++) st->temp_buffer[offset] = st->temp_buffer[offset + 1];
    st->temp_buffer[9] = old9;
    st->temp_buffer[9] = temperature;
    st->temp_last = avg;
    st->temp_average = avg;
    st->temp_sum_average = st->temp_sum_average + avg;
    st->temp_running_average = st->temp_sum_average / (float)(indexMinusOne + 1);
    double t = (double)avg;
    double poly =
        t * -0.03786363 +
        t * t * -0.7637396454811096 +
        pow(t, 3.0) * 0.061271119862794876 +
        pow(t, 4.0) * -0.0019132299348711967 +
        pow(t, 5.0) * 0.00002677628435776569 +
        pow(t, 6.0) * -0.00000013804908860493015 +
        65.21018525;
    float poly_f = (float)poly;
    return input + (input - 0.5f) * ((34.0f - poly_f) * 0.04f);
}

static int32_t v115g_cj_evaluate(SibionicsV115GState *st, float current, int32_t index) {
    int32_t flag = (current > 70.0f && index < 60) ? 1 : 0;
    double mean = ((double)st->cj_previous[1] + (double)current) * 0.5;
    double d1 = (double)st->cj_previous[1] - mean;
    double d2 = (double)current - mean;
    double varianceValue = (d1 * d1 + d2 * d2) * 0.5;
    st->cj_abnormal_flag = flag;
    st->cj_last_current = st->cj_previous[1];
    st->cj_previous[1] = current;
    st->cj_variance = (float)varianceValue;
    if (
        (fabsf(st->cj_previous[0] - current) > 3.5f && varianceValue > 1.0 && index > 20 && flag == 0) ||
        (current < 1.0f && index < 60) ||
        (current <= 0.01f && index < 2880) ||
        (current < 1.0f && index > 2879) ||
        (st->cj_last_abnormal_flag == 1 && st->cj_max_current > 0.0f && index > 20 && st->cj_max_current < current)
    ) {
        flag = 1;
        st->cj_abnormal_flag = 1;
    }
    if ((st->cj_max_current < current && index > 20 && flag == 0) ||
        (index < 21 && current < 10.0f && st->cj_max_current < current)) {
        st->cj_max_current = current;
    }
    st->cj_previous[0] = current;
    st->cj_last_abnormal_flag = flag;
    return flag;
}

static int32_t v115g_abnormal_evaluate(SibionicsV115GState *st, float raw, float temperatureC, int32_t index) {
    for (int i = 0; i < 14; i++) st->abnormal_flags[i] = st->abnormal_flags[i + 1];
    st->abnormal_flags[14] = (float)v115g_cj_evaluate(st, raw, index);
    float count = 0.0f;
    if (index > 14) {
        for (int i = 0; i < 15; i++) {
            if (st->abnormal_flags[i] == 1.0f) count += 1.0f;
        }
    }
    st->abnormal_zero_streak = (raw == 0.0f) ? (st->abnormal_zero_streak + 1) : 0;
    int32_t output = (temperatureC < 10.0f) ? 1 : ((temperatureC > 42.0f) ? 2 : 0);
    if (st->abnormal_zero_streak >= 2) output |= 0x10;
    if (count >= 7.0f) output |= 0x20;
    return output;
}

static float v115g_correction_update(SibionicsV115GState *st, float previousCorrected, float rawValue, int32_t index) {
    float raw = rawValue;
    float older = st->corr_previous1;
    float previous = st->corr_current;
    float reference = (previousCorrected != 0.0f) ? previousCorrected : 1.0f;
    st->corr_previous2 = older;
    st->corr_previous1 = previous;
    st->corr_current = raw;
    float threshold = reference * 10.0f;
    if (index > 0 && (threshold < fabsf(raw - previous) || threshold < fabsf(raw - older))) {
        if (threshold < raw - previous || threshold < raw - older) {
            raw = previous + 1.0f;
        } else if (raw - previous <= -threshold || raw - older <= -threshold) {
            if (fabsf(raw - older) < 3.0f) {
                st->corr_current = older;
                return older;
            }
            raw = previous - 1.0f;
        }
        st->corr_current = raw;
    }
    return raw;
}

static float v115g_filter_stage_update(SibionicsV115GState *st, int s, float input, int32_t n) {
    const float *a = V115G_FILTER_A[s];
    const float *b = V115G_FILTER_B[s];
    float *y = st->filter_y[s];
    float *x = st->filter_x[s];
    if (n == 0) {
        y[0] = b[0] * input;
        x[0] = input;
        return y[0];
    }
    if (n == 1) {
        y[1] = (b[0] * input + b[1] * x[0]) - a[1] * y[0];
        x[1] = input;
        return y[1];
    }
    y[2] = (b[0] * input + b[1] * x[1] + b[2] * x[0]) - a[1] * y[1] - a[2] * y[0];
    float oldX1 = x[1];
    x[1] = input;
    x[0] = oldX1;
    y[0] = y[1];
    y[1] = y[2];
    return y[2];
}

static float v115g_esa_comp_mean(const SibionicsV115GState *st) {
    float s = 0.0f;
    for (int i = 0; i < 5; i++) s += st->esa_buffer[i];
    return s / 5.0f;
}

static float v115g_esa_update(SibionicsV115GState *st, float current, float compensation) {
    float f1 = st->esa_buffer[1];
    float f2 = st->esa_buffer[2];
    float f3 = st->esa_buffer[3];
    float f4 = st->esa_buffer[4];
    st->esa_buffer[0] = f1;
    st->esa_buffer[1] = f2;
    st->esa_buffer[2] = f3;
    st->esa_buffer[3] = f4;
    st->esa_buffer[4] = compensation;
    return current + ((f1 + f2 + f3 + f4 + compensation) / 5.0f);
}

static float v115g_deconv_update(SibionicsV115GState *st, float input) {
    for (int i = 0; i < 29; i++) st->deconv_buffer[i] = st->deconv_buffer[i + 1];
    st->deconv_buffer[29] = input;
    if (input > 15.0f || input < 3.5f) return input;
    float acc = 0.0f;
    for (int offset = 0; offset < 30; offset++) {
        acc += st->deconv_buffer[29 - offset] * V115G_DECONV_COEFF[offset];
    }
    return acc * 6.7f;
}

static bool v115g_late_temp_delta(float tRM20, float *out) {
    if (tRM20 < 10.0f)      *out = tRM20 + 20.0f - 30.5f;
    else if (tRM20 < 11.0f) *out = tRM20 + 20.0f - 31.5f;
    else if (tRM20 < 12.0f) *out = tRM20 + 20.0f - 32.5f;
    else if (tRM20 < 13.0f) *out = tRM20 + 20.0f - 33.5f;
    else if (tRM20 < 14.0f) *out = tRM20 + 20.0f - 34.0f;
    else if (tRM20 < 14.5f) *out = tRM20 + 20.0f - 34.5f;
    else if (tRM20 < 15.0f) *out = tRM20 + 20.0f - 35.0f;
    else if (tRM20 < 15.5f) *out = tRM20 + 20.0f - 36.0f;
    else return false;
    return true;
}

static float v115g_hot_join(float tRM20) {
    float delta;
    if (tRM20 < 9.0f)       delta = tRM20 + 20.0f - 31.2f;
    else if (tRM20 < 10.0f) delta = tRM20 + 20.0f - 32.2f;
    else if (tRM20 < 11.0f) delta = tRM20 + 20.0f - 33.2f;
    else if (tRM20 < 12.0f) delta = tRM20 + 20.0f - 33.7f;
    else if (tRM20 < 13.0f) delta = tRM20 + 20.0f - 34.2f;
    else if (tRM20 < 14.0f) delta = tRM20 + 20.0f - 34.7f;
    else if (tRM20 < 14.5f) delta = tRM20 + 20.0f - 35.0f;
    else if (tRM20 < 15.0f) delta = tRM20 + 20.0f - 35.2f;
    else if (tRM20 < 15.5f) delta = tRM20 + 20.0f - 35.7f;
    else return 0.0f;
    return delta * 0.2f + 0.3f;
}

static float v115g_hot_adjustment(const SibionicsV115GState *st, int32_t index, float tRM20, float tDownAvg) {
    float f444 = clip_float(st, 0x444);
    if (clip_float(st, 0x440) > 8.6f && (f444 > 9.0f || clip_float(st, 0x440) - f444 < 2.0f) && clip_float(st, 0x498) > 10.0f) return 0.2f;
    if (tDownAvg < 10.5f && f444 > 8.5f) return 0.3f;
    int32_t i468 = clip_int(st, 0x468);
    if (i468 == 1 && clip_float(st, 0x3e4) < 2.8f) return 0.5f;
    if (index < 0x5a5) {
        if (f444 >= 9.0f || (i468 != 1 && tDownAvg >= 11.5f && clip_float(st, 0x4a0) >= 5.3f)) return 0.3f;
        float delta;
        if (tRM20 < 9.0f)       delta = tRM20 + 20.0f - 31.7f;
        else if (tRM20 < 10.0f) delta = tRM20 + 20.0f - 32.7f;
        else if (tRM20 < 11.0f) delta = tRM20 + 20.0f - 33.7f;
        else if (tRM20 < 12.0f) delta = tRM20 + 20.0f - 34.0f;
        else if (tRM20 < 13.0f) delta = tRM20 + 20.0f - 34.3f;
        else if (tRM20 < 14.0f) delta = tRM20 + 20.0f - 34.7f;
        else if (tRM20 < 14.5f) delta = tRM20 + 20.0f - 35.0f;
        else if (tRM20 < 15.0f) delta = tRM20 + 20.0f - 35.2f;
        else if (tRM20 < 15.5f) delta = tRM20 + 20.0f - 35.7f;
        else return 0.0f;
        return delta * 0.2f + 0.3f;
    }
    if (clip_float(st, 0x4a0) >= 5.3f) {
        if (i468 != 1) return 0.3f;
        float f3f8 = clip_float(st, 0x3f8);
        if (f3f8 >= 42.0f && f3f8 < 72.0f && clip_float(st, 0x498) > 9.5f) {
            if (f444 >= 9.0f || clip_float(st, 0x4e0) >= 3.9f) return 0.3f;
            float gap = clip_float(st, 0x3c0) - clip_float(st, 0x3dc);
            if (clip_float(st, 0x3a8) - clip_float(st, 0x3c0) < 0.65f || gap > 1.0f || gap < 0.4f) return v115g_hot_join(tRM20);
        }
        return 0.3f;
    }
    if (f444 >= 9.0f || (clip_float(st, 0x3c0) - clip_float(st, 0x3dc) <= 1.0f && clip_float(st, 0x3c0) - clip_float(st, 0x3dc) >= 0.4f)) {
        if (i468 != 1) return 0.3f;
        float f3f8 = clip_float(st, 0x3f8);
        if (f3f8 >= 42.0f && f3f8 < 72.0f && clip_float(st, 0x498) > 9.5f) {
            if (f444 >= 9.0f || clip_float(st, 0x4e0) >= 3.9f) return 0.3f;
            float gap = clip_float(st, 0x3c0) - clip_float(st, 0x3dc);
            if (clip_float(st, 0x3a8) - clip_float(st, 0x3c0) < 0.65f || gap > 1.0f || gap < 0.4f) return v115g_hot_join(tRM20);
        }
        return 0.3f;
    }
    return v115g_hot_join(tRM20);
}

static float v115g_late_high_adjustment(const SibionicsV115GState *st, int32_t index, float tRM20, float f444) {
    if (clip_int(st, 0x47c) == 1 && clip_int(st, 0x4c0) == 1) {
        float f3dc = clip_float(st, 0x3dc);
        if ((f3dc >= 3.9f || f444 <= 7.0f || clip_float(st, 0x3a8) - f3dc <= 0.85f || clip_float(st, 0x440) <= 7.0f) &&
            (f3dc >= 4.2f || f444 <= 7.0f || clip_float(st, 0x3a8) - f3dc <= 1.8f || clip_float(st, 0x440) <= 7.0f)) {
            float delta;
            if (tRM20 < 9.0f) delta = tRM20 + 20.0f - 29.5f;
            else if (!v115g_late_temp_delta(tRM20, &delta)) return 0.0f;
            return delta * 0.25f + 0.3f;
        }
    } else if (
        (clip_float(st, 0x4a0) < 4.1f && -0.3f < clip_float(st, 0x4b8) && clip_float(st, 0x4b4) < 0.3f && clip_float(st, 0x4b4) - fabsf(clip_float(st, 0x4b8)) < 0.03f) ||
        (index / 5 > 0xd81 && f444 < 8.5f)
    ) {
        if ((clip_float(st, 0x3dc) >= 3.9f || f444 <= 7.0f || clip_float(st, 0x3a8) - clip_float(st, 0x3dc) <= 0.85f || clip_float(st, 0x440) <= 7.0f) &&
            (clip_int(st, 0x4c0) != 0 || clip_float(st, 0x4b8) >= -0.27f) &&
            (f444 >= 6.0f || clip_float(st, 0x4a0) <= 5.0f || clip_float(st, 0x3f8) <= 72.0f)) {
            if (tRM20 < 9.0f) return (tRM20 + 20.0f - 31.0f) * 0.2f + 0.3f;
            float delta;
            if (!v115g_late_temp_delta(tRM20, &delta)) return 0.0f;
            return delta * 0.2f + 0.3f;
        }
    } else if (clip_int(st, 0x47c) < 1) {
        return (clip_int(st, 0x4c0) == 1) ? 0.3f : 0.5f;
    }
    return 0.3f;
}

static float v115g_adjustment(const SibionicsV115GState *st, int32_t index, float tRM20, float tDownAvg) {
    int32_t stageCount = index / 5 - 1;
    if (stageCount <= 4) return 0.5f;
    if (index < 0x442) {
        if (clip_float(st, 0x3b0) >= 18.5f) return v115g_hot_adjustment(st, index, tRM20, tDownAvg);
        float f4a0 = clip_float(st, 0x4a0);
        if (f4a0 >= 7.2f && (tDownAvg >= 11.0f || f4a0 <= 7.8f) && clip_float(st, 0x414) - f4a0 >= 0.8f) return 0.3f;
        float f444 = clip_float(st, 0x444);
        if (clip_float(st, 0x440) > 8.6f && (f444 > 9.0f || clip_float(st, 0x440) - f444 < 2.0f) && clip_float(st, 0x498) > 10.0f) return 0.2f;
        if (tDownAvg < 10.5f && f444 > 8.5f) return 0.3f;
        if (clip_int(st, 0x468) == 1 && clip_float(st, 0x3e4) < 2.8f) return 0.5f;
        if (tDownAvg < 11.0f && f4a0 <= 5.0f) {
            float delta;
            if (tRM20 < 9.0f) delta = tRM20 + 20.0f - 32.5f;
            else if (tRM20 < 10.0f) delta = tRM20 + 20.0f - 33.5f;
            else if (tRM20 < 11.0f) delta = tRM20 + 20.0f - 34.5f;
            else if (tRM20 < 15.0f) delta = tRM20 + 20.0f - 35.0f;
            else return 0.3f;
            return delta * 0.2f + 0.3f;
        }
        float delta;
        if (tRM20 < 9.0f) delta = tRM20 + 20.0f - 32.0f;
        else if (tRM20 < 10.0f) delta = tRM20 + 20.0f - 33.0f;
        else if (tRM20 < 11.0f) delta = tRM20 + 20.0f - 34.0f;
        else if (tRM20 < 12.0f) delta = tRM20 + 20.0f - 32.0f;
        else if (tRM20 < 13.0f) delta = tRM20 + 20.0f - 35.0f;
        else if (tRM20 < 14.0f) delta = tRM20 + 20.0f - 36.0f;
        else if (tRM20 < 14.5f) delta = tRM20 + 20.0f - 35.0f;
        else if (tRM20 < 15.5f) delta = tRM20 + 20.0f - 36.5f;
        else return 0.3f;
        return delta * 0.2f + 0.3f;
    }
    if (index < 0x1685) return v115g_hot_adjustment(st, index, tRM20, tDownAvg);
    float f444 = clip_float(st, 0x444);
    if (f444 >= 8.5f) return v115g_late_high_adjustment(st, index, tRM20, f444);
    float delta = clip_float(st, 0x3a8) - clip_float(st, 0x3dc);
    if (delta >= 1.2f || clip_int(st, 0x47c) < 1) return v115g_late_high_adjustment(st, index, tRM20, f444);
    float denominator = clip_float(st, 0x414) - clip_float(st, 0x4a0);
    float numerator = clip_float(st, 0x49c) - clip_float(st, 0x414);
    float ratio = (denominator != 0.0f) ? (numerator / denominator) : ((numerator < 0.0f) ? -INFINITY : INFINITY);
    if (clip_float(st, 0x4b8) <= -0.31f && clip_float(st, 0x4b8) + clip_float(st, 0x4b4) >= -0.05f && ratio <= 1.3f) return v115g_late_high_adjustment(st, index, tRM20, f444);
    if (clip_float(st, 0x4b4) >= 0.35f) return v115g_late_high_adjustment(st, index, tRM20, f444);
    if ((f444 > 7.0f && clip_float(st, 0x3dc) < 3.9f && delta > 0.85f && clip_float(st, 0x440) > 7.0f) ||
        (clip_float(st, 0x4a0) > 5.5f && clip_float(st, 0x49c) < 8.5f)) return 0.3f;
    float temperatureDelta;
    if (tRM20 < 9.0f) temperatureDelta = tRM20 + 20.0f - 29.5f;
    else if (!v115g_late_temp_delta(tRM20, &temperatureDelta)) return 0.0f;
    return temperatureDelta * 0.2f + 0.3f;
}

static void v115g_publish_obs(SibionicsV115GState *st, float compensated, int32_t flags, int32_t index) {
    if (!st->has_stage_state || !isfinite(compensated) || st->sensitivity <= 0.0f) {
        st->has_observation = false;
        return;
    }
    float adjusted = (compensated - st->held_base) / st->sensitivity;
    float calibrated = adjusted + st->held_esa_compensation;
    st->has_observation = true;
    st->latest_observation.calibrated_mmol = calibrated;
    st->latest_observation.chemical_mmol = fmaxf(compensated / st->sensitivity, 0.0f);
    st->latest_observation.sensor_state_compensation_mmol = st->held_esa_compensation;
    st->latest_observation.quality_flags = flags;
    st->latest_observation.factory_sensitivity = read_le_f32(st->clip, 0x20c);
    st->latest_observation.active_sensitivity = st->sensitivity;
    st->latest_observation.sensor_age_minutes = index;
    st->latest_observation.family = 115;
}

void sib_v115g_init(SibionicsV115GState *st, float decoded_sensitivity) {
    st->decoded_sensitivity = isfinite(decoded_sensitivity) ? decoded_sensitivity : V115G_DEFAULT_SENSITIVITY;
    sib_v115g_reset(st);
}

void sib_v115g_configure(SibionicsV115GState *st, float decoded_sensitivity) {
    float norm = isfinite(decoded_sensitivity) ? decoded_sensitivity : V115G_DEFAULT_SENSITIVITY;
    if (norm == st->decoded_sensitivity) return;
    st->decoded_sensitivity = norm;
    sib_v115g_reset(st);
}

void sib_v115g_reset(SibionicsV115GState *st) {
    float sens = st->decoded_sensitivity;
    memset(st, 0, sizeof(*st));
    st->decoded_sensitivity = sens;
    st->sensitivity = v115g_change_sensitivity(sens);
    st->corr_sensitivity = st->sensitivity;
    st->kalman_mn = 1.2000000476837158f;
    st->kalman_pn = 0.5f;
    st->kalman_ec = 0.0001f;
    sib_v115g_clip_init(st->clip, st->adjustment, st->calibration);
}

bool sib_v115g_process(SibionicsV115GState *st, float raw_mmol, float temp_c, int32_t index, float *out_display_mmol) {
    if (!isfinite(raw_mmol) || raw_mmol <= 0.0f) {
        st->has_chemical_signal = false;
        return false;
    }
    int32_t indexMinusOne = (index - 1 > 0) ? (index - 1) : 0;
    int32_t flags = v115g_abnormal_evaluate(st, raw_mmol, temp_c, indexMinusOne);
    float corrected = v115g_correction_update(st, st->sensitivity, raw_mmol, indexMinusOne);
    if ((flags & 0x30) != 0) {
        st->has_chemical_signal = false;
        return false;
    }
    float filtered = v115g_kalman_update(st, corrected, index);
    float compensated = v115g_temp_update(st, temp_c, filtered, indexMinusOne);
    st->has_chemical_signal = true;
    st->latest_chemical_mmol = fmaxf(compensated / st->sensitivity, 0.0f);
    st->latest_quality_flags = flags;
    v115g_publish_obs(st, compensated, flags, index);
    st->last_ig = st->ig;
    if (index % 5 != 0) return false;

    float averageMinus20 = st->temp_average - 20.0f;
    float runningMinus20 = st->temp_running_average - 20.0f;
    if (averageMinus20 - runningMinus20 > 0.0f) {
        st->temp_up_count++;
        st->temp_up_sum += averageMinus20;
    } else if (averageMinus20 - runningMinus20 < 0.0f) {
        st->temp_down_count++;
        st->temp_down_sum += averageMinus20;
    }
    float upAverage = (st->temp_up_count > 0) ? (st->temp_up_sum / (float)st->temp_up_count) : 0.0f;
    float downAverage = (st->temp_down_count > 0) ? (st->temp_down_sum / (float)st->temp_down_count) : 0.0f;
    float base = v115g_adjustment(st, index, runningMinus20, downAverage);
    float initialSens = read_le_f32(st->clip, 0x20c);
    float activeSens = read_le_f32(st->clip, 0x208);
    float adjusted = (base < 0.0f && initialSens * 0.95f > activeSens)
        ? ((compensated - 0.2f) / st->sensitivity)
        : ((compensated - base) / st->sensitivity);
    int32_t filterN = index / 5 - 1;
    float outFilters[5];
    for (int s = 0; s < 5; s++) outFilters[s] = v115g_filter_stage_update(st, s, adjusted, filterN);
    sib_v115g_clip_update(
        st->clip, st->adjustment, st->calibration,
        (double)adjusted, (double)outFilters[0], (double)outFilters[1],
        (double)outFilters[2], (double)outFilters[3], (double)outFilters[4],
        (double)runningMinus20, (double)upAverage, (double)downAverage,
        (double)base, filterN
    );
    st->sensitivity = read_le_f32(st->clip, 0x208);
    float compSize = read_le_f32(st->clip, 0x250);
    float esaValue = v115g_esa_update(st, adjusted, compSize);
    st->held_base = base;
    st->held_esa_compensation = v115g_esa_comp_mean(st);
    st->has_stage_state = true;
    v115g_publish_obs(st, compensated, flags, index);
    st->ig = v115g_deconv_update(st, esaValue);
    float display = st->ig + st->calibration_compensation;
    float rounded = v115g_native_round(fmaxf(display, 0.0f));
    if (out_display_mmol) *out_display_mmol = rounded;
    return isfinite(rounded);
}

/* Big-endian DataOutputStream/DataInputStream helpers for binary compatibility */
typedef struct {
    uint8_t *buf;
    size_t cap;
    size_t pos;
    bool overflow;
} BeWriter;

static void be_w_u8(BeWriter *w, uint8_t v) {
    if (w->pos + 1 > w->cap) { w->overflow = true; return; }
    w->buf[w->pos++] = v;
}
static void be_w_i32(BeWriter *w, int32_t val) {
    if (w->pos + 4 > w->cap) { w->overflow = true; return; }
    uint32_t v = (uint32_t)val;
    w->buf[w->pos++] = (uint8_t)(v >> 24);
    w->buf[w->pos++] = (uint8_t)(v >> 16);
    w->buf[w->pos++] = (uint8_t)(v >> 8);
    w->buf[w->pos++] = (uint8_t)(v);
}
static void be_w_f32(BeWriter *w, float f) {
    int32_t bits;
    memcpy(&bits, &f, 4);
    be_w_i32(w, bits);
}
static void be_w_bytes(BeWriter *w, const uint8_t *src, size_t n) {
    if (w->pos + n > w->cap) { w->overflow = true; return; }
    memcpy(w->buf + w->pos, src, n);
    w->pos += n;
}

typedef struct {
    const uint8_t *buf;
    size_t len;
    size_t pos;
    bool underflow;
} BeReader;

static uint8_t be_r_u8(BeReader *r) {
    if (r->pos + 1 > r->len) { r->underflow = true; return 0; }
    return r->buf[r->pos++];
}
static int32_t be_r_i32(BeReader *r) {
    if (r->pos + 4 > r->len) { r->underflow = true; return 0; }
    uint32_t v = (((uint32_t)r->buf[r->pos]) << 24) |
                 (((uint32_t)r->buf[r->pos + 1]) << 16) |
                 (((uint32_t)r->buf[r->pos + 2]) << 8) |
                 ((uint32_t)r->buf[r->pos + 3]);
    r->pos += 4;
    return (int32_t)v;
}
static float be_r_f32(BeReader *r) {
    int32_t bits = be_r_i32(r);
    float f;
    memcpy(&f, &bits, 4);
    return f;
}
static void be_r_bytes(BeReader *r, uint8_t *dst, size_t n) {
    if (r->pos + n > r->len) { r->underflow = true; return; }
    memcpy(dst, r->buf + r->pos, n);
    r->pos += n;
}

size_t sib_v115g_snapshot(const SibionicsV115GState *st, uint8_t *out_buf, size_t max_len) {
    if (!out_buf) return 0;
    BeWriter w = { out_buf, max_len, 0, false };
    be_w_i32(&w, V115G_SNAPSHOT_MAGIC);
    be_w_i32(&w, V115G_SNAPSHOT_VERSION);
    be_w_f32(&w, st->decoded_sensitivity);
    be_w_f32(&w, st->sensitivity);
    be_w_f32(&w, st->last_ig);
    be_w_f32(&w, st->ig);
    be_w_f32(&w, st->calibration_compensation);
    for (int i = 0; i < 15; i++) be_w_f32(&w, st->abnormal_flags[i]);
    be_w_i32(&w, st->abnormal_zero_streak);
    be_w_f32(&w, st->cj_last_current);
    be_w_i32(&w, st->cj_abnormal_flag);
    for (int i = 0; i < 2; i++) be_w_f32(&w, st->cj_previous[i]);
    be_w_f32(&w, st->cj_variance);
    be_w_i32(&w, st->cj_last_abnormal_flag);
    be_w_f32(&w, st->cj_max_current);
    be_w_f32(&w, st->corr_sensitivity);
    be_w_f32(&w, st->corr_last_s);
    be_w_i32(&w, st->corr_s_flag);
    be_w_f32(&w, st->corr_previous2);
    be_w_f32(&w, st->corr_previous1);
    be_w_f32(&w, st->corr_current);
    be_w_f32(&w, st->kalman_state);
    be_w_f32(&w, st->kalman_previous);
    be_w_f32(&w, st->kalman_p_minus);
    be_w_f32(&w, st->kalman_gain);
    be_w_f32(&w, st->kalman_mn);
    be_w_f32(&w, st->kalman_pn);
    be_w_f32(&w, st->kalman_ec);
    for (int i = 0; i < 10; i++) be_w_f32(&w, st->temp_buffer[i]);
    be_w_f32(&w, st->temp_last);
    be_w_f32(&w, st->temp_average);
    be_w_f32(&w, st->temp_sum_average);
    be_w_f32(&w, st->temp_running_average);
    for (int s = 0; s < 5; s++) {
        for (int i = 0; i < 3; i++) be_w_f32(&w, st->filter_y[s][i]);
        for (int i = 0; i < 2; i++) be_w_f32(&w, st->filter_x[s][i]);
    }
    for (int i = 0; i < 5; i++) be_w_f32(&w, st->esa_buffer[i]);
    for (int i = 0; i < 30; i++) be_w_f32(&w, st->deconv_buffer[i]);
    be_w_i32(&w, st->temp_up_count);
    be_w_i32(&w, st->temp_down_count);
    be_w_f32(&w, st->temp_up_sum);
    be_w_f32(&w, st->temp_down_sum);
    be_w_f32(&w, st->held_base);
    be_w_f32(&w, st->held_esa_compensation);
    be_w_u8(&w, st->has_stage_state ? 1 : 0);

    be_w_i32(&w, V115G_CLIP_SNAPSHOT_SIZE);
    uint8_t clip_hdr[20];
    write_le_i32(clip_hdr, 0, V115G_CLIP_SNAPSHOT_MAGIC);
    write_le_i32(clip_hdr, 4, V115G_CLIP_SNAPSHOT_VERSION);
    write_le_i32(clip_hdr, 8, SIB_V115G_CLIP_SIZE);
    write_le_i32(clip_hdr, 12, SIB_V115G_ADJUSTMENT_SIZE);
    write_le_i32(clip_hdr, 16, SIB_V115G_CALIBRATION_SIZE);
    be_w_bytes(&w, clip_hdr, 20);
    be_w_bytes(&w, st->clip, SIB_V115G_CLIP_SIZE);
    be_w_bytes(&w, st->adjustment, SIB_V115G_ADJUSTMENT_SIZE);
    be_w_bytes(&w, st->calibration, SIB_V115G_CALIBRATION_SIZE);
    return w.overflow ? 0 : w.pos;
}

bool sib_v115g_restore(SibionicsV115GState *st, float decoded_sensitivity, const uint8_t *buf, size_t len) {
    if (!buf || len == 0) return false;
    BeReader r = { buf, len, 0, false };
    if (be_r_i32(&r) != V115G_SNAPSHOT_MAGIC) return false;
    int32_t version = be_r_i32(&r);
    if (version != V115G_SNAPSHOT_VERSION && version != V115G_PRE_OBS_VERSION) return false;
    float snap_sens = be_r_f32(&r);
    int32_t b1, b2;
    memcpy(&b1, &snap_sens, 4);
    memcpy(&b2, &decoded_sensitivity, 4);
    if (b1 != b2) return false;

    SibionicsV115GState tmp;
    memset(&tmp, 0, sizeof(tmp));
    tmp.decoded_sensitivity = decoded_sensitivity;
    tmp.sensitivity = be_r_f32(&r);
    tmp.last_ig = be_r_f32(&r);
    tmp.ig = be_r_f32(&r);
    tmp.calibration_compensation = be_r_f32(&r);
    for (int i = 0; i < 15; i++) tmp.abnormal_flags[i] = be_r_f32(&r);
    tmp.abnormal_zero_streak = be_r_i32(&r);
    tmp.cj_last_current = be_r_f32(&r);
    tmp.cj_abnormal_flag = be_r_i32(&r);
    for (int i = 0; i < 2; i++) tmp.cj_previous[i] = be_r_f32(&r);
    tmp.cj_variance = be_r_f32(&r);
    tmp.cj_last_abnormal_flag = be_r_i32(&r);
    tmp.cj_max_current = be_r_f32(&r);
    tmp.corr_sensitivity = be_r_f32(&r);
    tmp.corr_last_s = be_r_f32(&r);
    tmp.corr_s_flag = be_r_i32(&r);
    tmp.corr_previous2 = be_r_f32(&r);
    tmp.corr_previous1 = be_r_f32(&r);
    tmp.corr_current = be_r_f32(&r);
    tmp.kalman_state = be_r_f32(&r);
    tmp.kalman_previous = be_r_f32(&r);
    tmp.kalman_p_minus = be_r_f32(&r);
    tmp.kalman_gain = be_r_f32(&r);
    tmp.kalman_mn = be_r_f32(&r);
    tmp.kalman_pn = be_r_f32(&r);
    tmp.kalman_ec = be_r_f32(&r);
    for (int i = 0; i < 10; i++) tmp.temp_buffer[i] = be_r_f32(&r);
    tmp.temp_last = be_r_f32(&r);
    tmp.temp_average = be_r_f32(&r);
    tmp.temp_sum_average = be_r_f32(&r);
    tmp.temp_running_average = be_r_f32(&r);
    for (int s = 0; s < 5; s++) {
        for (int i = 0; i < 3; i++) tmp.filter_y[s][i] = be_r_f32(&r);
        for (int i = 0; i < 2; i++) tmp.filter_x[s][i] = be_r_f32(&r);
    }
    for (int i = 0; i < 5; i++) tmp.esa_buffer[i] = be_r_f32(&r);
    for (int i = 0; i < 30; i++) tmp.deconv_buffer[i] = be_r_f32(&r);
    tmp.temp_up_count = be_r_i32(&r);
    tmp.temp_down_count = be_r_i32(&r);
    tmp.temp_up_sum = be_r_f32(&r);
    tmp.temp_down_sum = be_r_f32(&r);
    if (version == V115G_SNAPSHOT_VERSION) {
        tmp.held_base = be_r_f32(&r);
        tmp.held_esa_compensation = be_r_f32(&r);
        tmp.has_stage_state = (be_r_u8(&r) != 0);
    }
    int32_t clipSize = be_r_i32(&r);
    if (clipSize != V115G_CLIP_SNAPSHOT_SIZE) return false;
    uint8_t clip_hdr[20];
    be_r_bytes(&r, clip_hdr, 20);
    if (r.underflow) return false;
    if (read_le_i32(clip_hdr, 0) != V115G_CLIP_SNAPSHOT_MAGIC ||
        read_le_i32(clip_hdr, 4) != V115G_CLIP_SNAPSHOT_VERSION ||
        read_le_i32(clip_hdr, 8) != SIB_V115G_CLIP_SIZE ||
        read_le_i32(clip_hdr, 12) != SIB_V115G_ADJUSTMENT_SIZE ||
        read_le_i32(clip_hdr, 16) != SIB_V115G_CALIBRATION_SIZE) return false;
    be_r_bytes(&r, tmp.clip, SIB_V115G_CLIP_SIZE);
    be_r_bytes(&r, tmp.adjustment, SIB_V115G_ADJUSTMENT_SIZE);
    be_r_bytes(&r, tmp.calibration, SIB_V115G_CALIBRATION_SIZE);
    if (r.underflow || r.pos != r.len) return false;
    *st = tmp;
    return true;
}
