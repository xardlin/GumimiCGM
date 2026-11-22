using System;
using System.IO;

namespace ParityVerifier {
    internal sealed class ExactV115GCore {
        private const float DEFAULT_DECODED_SENSITIVITY = 1.27f;
        private const int SNAPSHOT_MAGIC = 0x53494233;
        private const int SNAPSHOT_VERSION = 3;
        private const int PRE_OBSERVATION_SNAPSHOT_VERSION = 2;
        private const int MAX_CLIP_SNAPSHOT_BYTES = 8 * 1024;

        private static readonly float[] COEFFICIENTS = new float[] {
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

        private static readonly float[][] FILTER_A = new float[][] {
            new float[] { 1f,  1.5610181093215942f, 0.6413515210151672f },
            new float[] { 1f, -1.7786318063735962f, 0.8008026480674744f },
            new float[] { 1f, -1.9644606113433838f, 0.9650811553001404f },
            new float[] { 1f, -1.8226948976516724f, 0.8371816277503967f },
            new float[] { 1f, -1.5610181093215942f, 0.6413515210151672f }
        };

        private static readonly float[][] FILTER_B = new float[][] {
            new float[] { 0.8005924224853516f,    1.6011848449707031f,    0.8005924224853516f },
            new float[] { 0.005542720202356577f,  0.011085440404713154f,  0.005542720202356577f },
            new float[] { 0.00015515000268351287f,0.00031030000536702573f,0.00015515000268351287f },
            new float[] { 0.003621679963544011f,  0.007243359927088022f,  0.003621679963544011f },
            new float[] { 0.020083369687199593f,  0.040166739374399185f,  0.020083369687199593f }
        };

        private float decodedSensitivity;
        private float sensitivity;
        private float lastIg;
        private float ig;
        private float calibrationCompensation;

        private float[] abnormalFlags = new float[15];
        private int abnormalZeroStreak;
        private float cjLastCurrent;
        private int cjAbnormalFlag;
        private float[] cjPrevious = new float[2];
        private float cjVariance;
        private int cjLastAbnormalFlag;
        private float cjMaxCurrent;

        private float corrSensitivity;
        private float corrLastS;
        private int corrSFlag;
        private float corrPrevious2;
        private float corrPrevious1;
        private float corrCurrent;

        private float kalmanState;
        private float kalmanPrevious;
        private float kalmanPMinus;
        private float kalmanGain;
        private float kalmanMn = 1.2000000476837158f;
        private float kalmanPn = 0.5f;
        private float kalmanEc = 0.0001f;

        private float[] tempBuffer = new float[10];
        private float tempLast;
        private float tempAverage;
        private float tempSumAverage;
        private float tempRunningAverage;

        private float[][] filterY = new float[5][];
        private float[][] filterX = new float[5][];
        private ExactV115GClip clip = new ExactV115GClip();
        private float[] esaBuffer = new float[5];
        private float[] deconvBuffer = new float[30];

        private int tempUpCount;
        private int tempDownCount;
        private float tempUpSum;
        private float tempDownSum;
        private float heldBase;
        private float heldEsaCompensation;
        private bool hasStageState;

        public ExactV115GCore(float decodedSensitivity) {
            this.decodedSensitivity = decodedSensitivity;
            Reset();
        }

        public void Reset() {
            sensitivity = changeSensitivity(decodedSensitivity);
            lastIg = 0f; ig = 0f; calibrationCompensation = 0f;
            abnormalFlags = new float[15]; abnormalZeroStreak = 0;
            cjLastCurrent = 0f; cjAbnormalFlag = 0; cjPrevious = new float[2]; cjVariance = 0f; cjLastAbnormalFlag = 0; cjMaxCurrent = 0f;
            corrSensitivity = sensitivity; corrLastS = 0f; corrSFlag = 0; corrPrevious2 = 0f; corrPrevious1 = 0f; corrCurrent = 0f;
            kalmanState = 0f; kalmanPrevious = 0f; kalmanPMinus = 0f; kalmanGain = 0f;
            kalmanMn = 1.2000000476837158f; kalmanPn = 0.5f; kalmanEc = 0.0001f;
            tempBuffer = new float[10]; tempLast = 0f; tempAverage = 0f; tempSumAverage = 0f; tempRunningAverage = 0f;
            for (int i = 0; i < 5; i++) { filterY[i] = new float[3]; filterX[i] = new float[2]; }
            clip = new ExactV115GClip();
            esaBuffer = new float[5];
            deconvBuffer = new float[30];
            tempUpCount = 0; tempDownCount = 0; tempUpSum = 0f; tempDownSum = 0f;
            heldBase = 0f; heldEsaCompensation = 0f; hasStageState = false;
        }

        public float? Process(float rawMmol, float temperatureC, int index) {
            if (!Rt.isFinite(rawMmol) || rawMmol <= 0f) return null;
            int indexMinusOne = Math.Max(index - 1, 0);
            int flags = abnormalEvaluate(rawMmol, temperatureC, indexMinusOne);
            float corrected = correctionUpdate(sensitivity, rawMmol, indexMinusOne);
            if ((flags & 0x30) != 0) return null;
            float filtered = kalmanUpdate(corrected, index);
            float compensated = tempUpdate(temperatureC, filtered, indexMinusOne);
            lastIg = ig;
            if (index % 5 != 0) return null;

            float averageMinus20 = tempAverage - 20f;
            float runningMinus20 = tempRunningAverage - 20f;
            if (averageMinus20 - runningMinus20 > 0f) {
                tempUpCount++; tempUpSum += averageMinus20;
            } else if (averageMinus20 - runningMinus20 < 0f) {
                tempDownCount++; tempDownSum += averageMinus20;
            }
            float upAverage = (tempUpCount > 0) ? (tempUpSum / (float)tempUpCount) : 0f;
            float downAverage = (tempDownCount > 0) ? (tempDownSum / (float)tempDownCount) : 0f;
            float baseVal = adjustment(index, runningMinus20, downAverage);
            float initSens = clip.InitialSensitivity();
            float actSens = clip.ActiveSensitivity();
            float adjusted = (baseVal < 0f && initSens * 0.95f > actSens)
                ? ((compensated - 0.2f) / sensitivity)
                : ((compensated - baseVal) / sensitivity);
            int stageCount = index / 5 - 1;
            float[] outF = new float[5];
            for (int s = 0; s < 5; s++) outF[s] = filterUpdate(s, adjusted, stageCount);
            clip.Update(adjusted, outF[0], outF[1], outF[2], outF[3], outF[4], runningMinus20, upAverage, downAverage, baseVal, stageCount);
            sensitivity = clip.ActiveSensitivity();
            float esaVal = esaUpdate(adjusted, clip.CompensationSize());
            heldBase = baseVal;
            float compMean = 0f; for (int i = 0; i < 5; i++) compMean += esaBuffer[i];
            heldEsaCompensation = compMean / 5f;
            hasStageState = true;
            ig = deconvUpdate(esaVal);
            float display = ig + calibrationCompensation;
            return nativeRound(Math.Max(display, 0f));
        }

        private float kalmanUpdate(float m, int index) {
            if (!Rt.isFinite(m)) return kalmanState;
            if (index <= 1) { kalmanState = m; return m; }
            kalmanPMinus = kalmanEc + kalmanPn;
            kalmanGain = kalmanPMinus / (kalmanPMinus + kalmanMn);
            float next = kalmanState + kalmanGain * (m - kalmanState);
            kalmanPrevious = kalmanState;
            kalmanState = next;
            kalmanEc = kalmanPMinus * (1f - kalmanGain);
            return kalmanState;
        }

        private float tempUpdate(float temperatureC, float value, int indexMinusOne) {
            float temperature = temperatureC;
            float input = value;
            if (temperature >= 42f) temperature = tempLast;
            float old1 = tempBuffer[1];
            float old9 = tempBuffer[9];
            double total = (double)old1 + (double)old9 + (double)temperature;
            for (int o = 2; o <= 8; o++) total += (double)tempBuffer[o];
            float avg = (float)(total / 10.0);
            if (indexMinusOne < 9) avg = temperature;
            tempBuffer[0] = old1;
            for (int o = 1; o <= 8; o++) tempBuffer[o] = tempBuffer[o + 1];
            tempBuffer[9] = old9;
            tempBuffer[9] = temperature;
            tempLast = avg;
            tempAverage = avg;
            tempSumAverage += avg;
            tempRunningAverage = tempSumAverage / (float)(indexMinusOne + 1);
            double t = (double)avg;
            double poly =
                t * -0.03786363 +
                t * t * -0.7637396454811096 +
                Math.Pow(t, 3.0) * 0.061271119862794876 +
                Math.Pow(t, 4.0) * -0.0019132299348711967 +
                Math.Pow(t, 5.0) * 0.00002677628435776569 +
                Math.Pow(t, 6.0) * -0.00000013804908860493015 +
                65.21018525;
            return input + (input - 0.5f) * ((34f - (float)poly) * 0.04f);
        }

        private int cjEvaluate(float current, int index) {
            int flag = (current > 70f && index < 60) ? 1 : 0;
            double mean = ((double)cjPrevious[1] + (double)current) * 0.5;
            double varianceValue = (Math.Pow(cjPrevious[1] - mean, 2.0) + Math.Pow(current - mean, 2.0)) * 0.5;
            cjAbnormalFlag = flag;
            cjLastCurrent = cjPrevious[1];
            cjPrevious[1] = current;
            cjVariance = (float)varianceValue;
            if (
                (Math.Abs(cjPrevious[0] - current) > 3.5f && varianceValue > 1.0 && index > 20 && flag == 0) ||
                (current < 1f && index < 60) ||
                (current <= 0.01f && index < 2880) ||
                (current < 1f && index > 2879) ||
                (cjLastAbnormalFlag == 1 && cjMaxCurrent > 0f && index > 20 && cjMaxCurrent < current)
            ) { flag = 1; cjAbnormalFlag = 1; }
            if ((cjMaxCurrent < current && index > 20 && flag == 0) || (index < 21 && current < 10f && cjMaxCurrent < current)) cjMaxCurrent = current;
            cjPrevious[0] = current;
            cjLastAbnormalFlag = flag;
            return flag;
        }

        private int abnormalEvaluate(float raw, float temperatureC, int index) {
            Array.Copy(abnormalFlags, 1, abnormalFlags, 0, abnormalFlags.Length - 1);
            abnormalFlags[abnormalFlags.Length - 1] = (float)cjEvaluate(raw, index);
            float count = 0f;
            if (index > 14) {
                for (int i = 0; i < abnormalFlags.Length; i++) if (abnormalFlags[i] == 1f) count += 1f;
            }
            abnormalZeroStreak = (raw == 0f) ? (abnormalZeroStreak + 1) : 0;
            int output = (temperatureC < 10f) ? 1 : ((temperatureC > 42f) ? 2 : 0);
            if (abnormalZeroStreak >= 2) output |= 0x10;
            if (count >= 7f) output |= 0x20;
            return output;
        }

        private float correctionUpdate(float prevCorr, float rawVal, int index) {
            float raw = rawVal;
            float older = corrPrevious1;
            float previous = corrCurrent;
            float reference = (prevCorr != 0f) ? prevCorr : 1f;
            corrPrevious2 = older;
            corrPrevious1 = previous;
            corrCurrent = raw;
            float threshold = reference * 10f;
            if (index > 0 && (threshold < Math.Abs(raw - previous) || threshold < Math.Abs(raw - older))) {
                if (threshold < raw - previous || threshold < raw - older) raw = previous + 1f;
                else if (raw - previous <= -threshold || raw - older <= -threshold) {
                    if (Math.Abs(raw - older) < 3f) { corrCurrent = older; return older; }
                    raw = previous - 1f;
                }
                corrCurrent = raw;
            }
            return raw;
        }

        private float filterUpdate(int s, float input, int n) {
            float[] a = FILTER_A[s], b = FILTER_B[s], y = filterY[s], x = filterX[s];
            if (n == 0) { y[0] = b[0] * input; x[0] = input; return y[0]; }
            if (n == 1) { y[1] = (b[0] * input + b[1] * x[0]) - a[1] * y[0]; x[1] = input; return y[1]; }
            y[2] = b[0] * input + b[1] * x[1] + b[2] * x[0] - a[1] * y[1] - a[2] * y[0];
            float oldX1 = x[1]; x[1] = input; x[0] = oldX1; y[0] = y[1]; y[1] = y[2];
            return y[2];
        }

        private float esaUpdate(float current, float comp) {
            float f1 = esaBuffer[1], f2 = esaBuffer[2], f3 = esaBuffer[3], f4 = esaBuffer[4];
            esaBuffer[0] = f1; esaBuffer[1] = f2; esaBuffer[2] = f3; esaBuffer[3] = f4; esaBuffer[4] = comp;
            return current + (f1 + f2 + f3 + f4 + comp) / 5f;
        }

        private float deconvUpdate(float input) {
            Array.Copy(deconvBuffer, 1, deconvBuffer, 0, deconvBuffer.Length - 1);
            deconvBuffer[deconvBuffer.Length - 1] = input;
            if (input > 15f || input < 3.5f) return input;
            float acc = 0f;
            for (int o = 0; o < COEFFICIENTS.Length; o++) acc += deconvBuffer[deconvBuffer.Length - 1 - o] * COEFFICIENTS[o];
            return acc * 6.7f;
        }

        private float clipFloat(int absOff) { return clip.FloatAt(absOff - 0x26c); }
        private int clipInt(int absOff) { return clip.IntAt(absOff - 0x26c); }

        private float adjustment(int index, float tRM20, float tDownAvg) {
            int stageCount = index / 5 - 1;
            if (stageCount <= 4) return 0.5f;
            if (index < 0x442) {
                if (clipFloat(0x3b0) >= 18.5f) return hotAdjustment(index, tRM20, tDownAvg);
                float f4a0 = clipFloat(0x4a0);
                if (f4a0 >= 7.2f && (tDownAvg >= 11f || f4a0 <= 7.8f) && clipFloat(0x414) - f4a0 >= 0.8f) return 0.3f;
                float f444 = clipFloat(0x444);
                if (clipFloat(0x440) > 8.6f && (f444 > 9f || clipFloat(0x440) - f444 < 2f) && clipFloat(0x498) > 10f) return 0.2f;
                if (tDownAvg < 10.5f && f444 > 8.5f) return 0.3f;
                if (clipInt(0x468) == 1 && clipFloat(0x3e4) < 2.8f) return 0.5f;
                if (tDownAvg < 11f && f4a0 <= 5f) {
                    float d;
                    if (tRM20 < 9f) d = tRM20 + 20f - 32.5f;
                    else if (tRM20 < 10f) d = tRM20 + 20f - 33.5f;
                    else if (tRM20 < 11f) d = tRM20 + 20f - 34.5f;
                    else if (tRM20 < 15f) d = tRM20 + 20f - 35f;
                    else return 0.3f;
                    return d * 0.2f + 0.3f;
                }
                float delta;
                if (tRM20 < 9f) delta = tRM20 + 20f - 32f;
                else if (tRM20 < 10f) delta = tRM20 + 20f - 33f;
                else if (tRM20 < 11f) delta = tRM20 + 20f - 34f;
                else if (tRM20 < 12f) delta = tRM20 + 20f - 32f;
                else if (tRM20 < 13f) delta = tRM20 + 20f - 35f;
                else if (tRM20 < 14f) delta = tRM20 + 20f - 36f;
                else if (tRM20 < 14.5f) delta = tRM20 + 20f - 35f;
                else if (tRM20 < 15.5f) delta = tRM20 + 20f - 36.5f;
                else return 0.3f;
                return delta * 0.2f + 0.3f;
            }
            if (index < 0x1685) return hotAdjustment(index, tRM20, tDownAvg);
            float f444L = clipFloat(0x444);
            if (f444L >= 8.5f) return lateHighAdjustment(index, tRM20, f444L);
            float dlt = clipFloat(0x3a8) - clipFloat(0x3dc);
            if (dlt >= 1.2f || clipInt(0x47c) < 1) return lateHighAdjustment(index, tRM20, f444L);
            float den = clipFloat(0x414) - clipFloat(0x4a0);
            float num = clipFloat(0x49c) - clipFloat(0x414);
            float ratio = (den != 0f) ? (num / den) : ((num < 0f) ? float.NegativeInfinity : float.PositiveInfinity);
            if (clipFloat(0x4b8) <= -0.31f && clipFloat(0x4b8) + clipFloat(0x4b4) >= -0.05f && ratio <= 1.3f) return lateHighAdjustment(index, tRM20, f444L);
            if (clipFloat(0x4b4) >= 0.35f) return lateHighAdjustment(index, tRM20, f444L);
            if ((f444L > 7f && clipFloat(0x3dc) < 3.9f && dlt > 0.85f && clipFloat(0x440) > 7f) ||
                (clipFloat(0x4a0) > 5.5f && clipFloat(0x49c) < 8.5f)) return 0.3f;
            float? td = (tRM20 < 9f) ? (float?)(tRM20 + 20f - 29.5f) : lateTempDelta(tRM20);
            if (!td.HasValue) return 0f;
            return td.Value * 0.2f + 0.3f;
        }

        private float hotAdjustment(int index, float tRM20, float tDownAvg) {
            float f444 = clipFloat(0x444);
            if (clipFloat(0x440) > 8.6f && (f444 > 9f || clipFloat(0x440) - f444 < 2f) && clipFloat(0x498) > 10f) return 0.2f;
            if (tDownAvg < 10.5f && f444 > 8.5f) return 0.3f;
            int i468 = clipInt(0x468);
            if (i468 == 1 && clipFloat(0x3e4) < 2.8f) return 0.5f;
            if (index < 0x5a5) {
                if (f444 >= 9f || (i468 != 1 && tDownAvg >= 11.5f && clipFloat(0x4a0) >= 5.3f)) return 0.3f;
                float d;
                if (tRM20 < 9f) d = tRM20 + 20f - 31.7f;
                else if (tRM20 < 10f) d = tRM20 + 20f - 32.7f;
                else if (tRM20 < 11f) d = tRM20 + 20f - 33.7f;
                else if (tRM20 < 12f) d = tRM20 + 20f - 34f;
                else if (tRM20 < 13f) d = tRM20 + 20f - 34.3f;
                else if (tRM20 < 14f) d = tRM20 + 20f - 34.7f;
                else if (tRM20 < 14.5f) d = tRM20 + 20f - 35f;
                else if (tRM20 < 15f) d = tRM20 + 20f - 35.2f;
                else if (tRM20 < 15.5f) d = tRM20 + 20f - 35.7f;
                else return 0f;
                return d * 0.2f + 0.3f;
            }
            if (clipFloat(0x4a0) >= 5.3f) {
                if (i468 != 1) return 0.3f;
                float f3f8 = clipFloat(0x3f8);
                if (f3f8 >= 42f && f3f8 < 72f && clipFloat(0x498) > 9.5f) {
                    if (f444 >= 9f || clipFloat(0x4e0) >= 3.9f) return 0.3f;
                    float gap = clipFloat(0x3c0) - clipFloat(0x3dc);
                    if (clipFloat(0x3a8) - clipFloat(0x3c0) < 0.65f || gap > 1f || gap < 0.4f) return hotJoin(tRM20);
                }
                return 0.3f;
            }
            if (f444 >= 9f || (clipFloat(0x3c0) - clipFloat(0x3dc) <= 1f && clipFloat(0x3c0) - clipFloat(0x3dc) >= 0.4f)) {
                if (i468 != 1) return 0.3f;
                float f3f8 = clipFloat(0x3f8);
                if (f3f8 >= 42f && f3f8 < 72f && clipFloat(0x498) > 9.5f) {
                    if (f444 >= 9f || clipFloat(0x4e0) >= 3.9f) return 0.3f;
                    float gap = clipFloat(0x3c0) - clipFloat(0x3dc);
                    if (clipFloat(0x3a8) - clipFloat(0x3c0) < 0.65f || gap > 1f || gap < 0.4f) return hotJoin(tRM20);
                }
                return 0.3f;
            }
            return hotJoin(tRM20);
        }

        private float hotJoin(float tRM20) {
            float d;
            if (tRM20 < 9f) d = tRM20 + 20f - 31.2f;
            else if (tRM20 < 10f) d = tRM20 + 20f - 32.2f;
            else if (tRM20 < 11f) d = tRM20 + 20f - 33.2f;
            else if (tRM20 < 12f) d = tRM20 + 20f - 33.7f;
            else if (tRM20 < 13f) d = tRM20 + 20f - 34.2f;
            else if (tRM20 < 14f) d = tRM20 + 20f - 34.7f;
            else if (tRM20 < 14.5f) d = tRM20 + 20f - 35f;
            else if (tRM20 < 15f) d = tRM20 + 20f - 35.2f;
            else if (tRM20 < 15.5f) d = tRM20 + 20f - 35.7f;
            else return 0f;
            return d * 0.2f + 0.3f;
        }

        private float lateHighAdjustment(int index, float tRM20, float f444) {
            if (clipInt(0x47c) == 1 && clipInt(0x4c0) == 1) {
                float f3dc = clipFloat(0x3dc);
                if ((f3dc >= 3.9f || f444 <= 7f || clipFloat(0x3a8) - f3dc <= 0.85f || clipFloat(0x440) <= 7f) &&
                    (f3dc >= 4.2f || f444 <= 7f || clipFloat(0x3a8) - f3dc <= 1.8f || clipFloat(0x440) <= 7f)) {
                    float? d = (tRM20 < 9f) ? (float?)(tRM20 + 20f - 29.5f) : lateTempDelta(tRM20);
                    if (!d.HasValue) return 0f;
                    return d.Value * 0.25f + 0.3f;
                }
            } else if ((clipFloat(0x4a0) < 4.1f && -0.3f < clipFloat(0x4b8) && clipFloat(0x4b4) < 0.3f && clipFloat(0x4b4) - Math.Abs(clipFloat(0x4b8)) < 0.03f) ||
                       (index / 5 > 0xd81 && f444 < 8.5f)) {
                if ((clipFloat(0x3dc) >= 3.9f || f444 <= 7f || clipFloat(0x3a8) - clipFloat(0x3dc) <= 0.85f || clipFloat(0x440) <= 7f) &&
                    (clipInt(0x4c0) != 0 || clipFloat(0x4b8) >= -0.27f) &&
                    (f444 >= 6f || clipFloat(0x4a0) <= 5f || clipFloat(0x3f8) <= 72f)) {
                    if (tRM20 < 9f) return (tRM20 + 20f - 31f) * 0.2f + 0.3f;
                    float? d = lateTempDelta(tRM20);
                    if (!d.HasValue) return 0f;
                    return d.Value * 0.2f + 0.3f;
                }
            } else if (clipInt(0x47c) < 1) {
                return (clipInt(0x4c0) == 1) ? 0.3f : 0.5f;
            }
            return 0.3f;
        }

        private static float? lateTempDelta(float tRM20) {
            if (tRM20 < 10f) return tRM20 + 20f - 30.5f;
            if (tRM20 < 11f) return tRM20 + 20f - 31.5f;
            if (tRM20 < 12f) return tRM20 + 20f - 32.5f;
            if (tRM20 < 13f) return tRM20 + 20f - 33.5f;
            if (tRM20 < 14f) return tRM20 + 20f - 34f;
            if (tRM20 < 14.5f) return tRM20 + 20f - 34.5f;
            if (tRM20 < 15f) return tRM20 + 20f - 35f;
            if (tRM20 < 15.5f) return tRM20 + 20f - 36f;
            return null;
        }

        private static float nativeRound(float value) {
            if (!Rt.isFinite(value)) return float.NaN;
            float scaled = value * 10f;
            if (value >= 4.2f) scaled += 0.5f;
            return ((int)scaled) / 10f;
        }

        private static float changeSensitivity(float decoded) {
            if (decoded < 0.8f) return 1.2000000476837158f;
            if (decoded > 2.5f) return 1.4500000476837158f;
            return decoded * 0.92f;
        }

        private static void writeBeInt(Stream s, int v) {
            s.WriteByte((byte)(v >> 24)); s.WriteByte((byte)(v >> 16));
            s.WriteByte((byte)(v >> 8));  s.WriteByte((byte)v);
        }
        private static void writeBeFloat(Stream s, float f) { writeBeInt(s, Rt.floatToRawBits(f)); }
        private static int readBeInt(Stream s) {
            int b0 = s.ReadByte(), b1 = s.ReadByte(), b2 = s.ReadByte(), b3 = s.ReadByte();
            if (b3 < 0) throw new EndOfStreamException();
            return (b0 << 24) | (b1 << 16) | (b2 << 8) | b3;
        }
        private static float readBeFloat(Stream s) { return Rt.intBitsToFloat(readBeInt(s)); }

        public byte[] Snapshot() {
            using (MemoryStream ms = new MemoryStream()) {
                writeBeInt(ms, SNAPSHOT_MAGIC);
                writeBeInt(ms, SNAPSHOT_VERSION);
                writeBeFloat(ms, decodedSensitivity);
                writeBeFloat(ms, sensitivity);
                writeBeFloat(ms, lastIg);
                writeBeFloat(ms, ig);
                writeBeFloat(ms, calibrationCompensation);
                for (int i = 0; i < 15; i++) writeBeFloat(ms, abnormalFlags[i]);
                writeBeInt(ms, abnormalZeroStreak);
                writeBeFloat(ms, cjLastCurrent);
                writeBeInt(ms, cjAbnormalFlag);
                for (int i = 0; i < 2; i++) writeBeFloat(ms, cjPrevious[i]);
                writeBeFloat(ms, cjVariance);
                writeBeInt(ms, cjLastAbnormalFlag);
                writeBeFloat(ms, cjMaxCurrent);
                writeBeFloat(ms, corrSensitivity);
                writeBeFloat(ms, corrLastS);
                writeBeInt(ms, corrSFlag);
                writeBeFloat(ms, corrPrevious2);
                writeBeFloat(ms, corrPrevious1);
                writeBeFloat(ms, corrCurrent);
                writeBeFloat(ms, kalmanState);
                writeBeFloat(ms, kalmanPrevious);
                writeBeFloat(ms, kalmanPMinus);
                writeBeFloat(ms, kalmanGain);
                writeBeFloat(ms, kalmanMn);
                writeBeFloat(ms, kalmanPn);
                writeBeFloat(ms, kalmanEc);
                for (int i = 0; i < 10; i++) writeBeFloat(ms, tempBuffer[i]);
                writeBeFloat(ms, tempLast);
                writeBeFloat(ms, tempAverage);
                writeBeFloat(ms, tempSumAverage);
                writeBeFloat(ms, tempRunningAverage);
                for (int s = 0; s < 5; s++) {
                    for (int i = 0; i < 3; i++) writeBeFloat(ms, filterY[s][i]);
                    for (int i = 0; i < 2; i++) writeBeFloat(ms, filterX[s][i]);
                }
                for (int i = 0; i < 5; i++) writeBeFloat(ms, esaBuffer[i]);
                for (int i = 0; i < 30; i++) writeBeFloat(ms, deconvBuffer[i]);
                writeBeInt(ms, tempUpCount);
                writeBeInt(ms, tempDownCount);
                writeBeFloat(ms, tempUpSum);
                writeBeFloat(ms, tempDownSum);
                writeBeFloat(ms, heldBase);
                writeBeFloat(ms, heldEsaCompensation);
                ms.WriteByte(hasStageState ? (byte)1 : (byte)0);
                byte[] clipBytes = clip.Snapshot();
                writeBeInt(ms, clipBytes.Length);
                ms.Write(clipBytes, 0, clipBytes.Length);
                return ms.ToArray();
            }
        }

        public bool Restore(byte[] snapshot) {
            if (snapshot == null || snapshot.Length == 0) return false;
            try {
                using (MemoryStream ms = new MemoryStream(snapshot)) {
                    if (readBeInt(ms) != SNAPSHOT_MAGIC) return false;
                    int version = readBeInt(ms);
                    if (version != SNAPSHOT_VERSION && version != PRE_OBSERVATION_SNAPSHOT_VERSION) return false;
                    if (Rt.floatToRawBits(readBeFloat(ms)) != Rt.floatToRawBits(decodedSensitivity)) return false;
                    sensitivity = readBeFloat(ms);
                    lastIg = readBeFloat(ms);
                    ig = readBeFloat(ms);
                    calibrationCompensation = readBeFloat(ms);
                    for (int i = 0; i < 15; i++) abnormalFlags[i] = readBeFloat(ms);
                    abnormalZeroStreak = readBeInt(ms);
                    cjLastCurrent = readBeFloat(ms);
                    cjAbnormalFlag = readBeInt(ms);
                    for (int i = 0; i < 2; i++) cjPrevious[i] = readBeFloat(ms);
                    cjVariance = readBeFloat(ms);
                    cjLastAbnormalFlag = readBeInt(ms);
                    cjMaxCurrent = readBeFloat(ms);
                    corrSensitivity = readBeFloat(ms);
                    corrLastS = readBeFloat(ms);
                    corrSFlag = readBeInt(ms);
                    corrPrevious2 = readBeFloat(ms);
                    corrPrevious1 = readBeFloat(ms);
                    corrCurrent = readBeFloat(ms);
                    kalmanState = readBeFloat(ms);
                    kalmanPrevious = readBeFloat(ms);
                    kalmanPMinus = readBeFloat(ms);
                    kalmanGain = readBeFloat(ms);
                    kalmanMn = readBeFloat(ms);
                    kalmanPn = readBeFloat(ms);
                    kalmanEc = readBeFloat(ms);
                    for (int i = 0; i < 10; i++) tempBuffer[i] = readBeFloat(ms);
                    tempLast = readBeFloat(ms);
                    tempAverage = readBeFloat(ms);
                    tempSumAverage = readBeFloat(ms);
                    tempRunningAverage = readBeFloat(ms);
                    for (int s = 0; s < 5; s++) {
                        for (int i = 0; i < 3; i++) filterY[s][i] = readBeFloat(ms);
                        for (int i = 0; i < 2; i++) filterX[s][i] = readBeFloat(ms);
                    }
                    for (int i = 0; i < 5; i++) esaBuffer[i] = readBeFloat(ms);
                    for (int i = 0; i < 30; i++) deconvBuffer[i] = readBeFloat(ms);
                    tempUpCount = readBeInt(ms);
                    tempDownCount = readBeInt(ms);
                    tempUpSum = readBeFloat(ms);
                    tempDownSum = readBeFloat(ms);
                    if (version == SNAPSHOT_VERSION) {
                        heldBase = readBeFloat(ms);
                        heldEsaCompensation = readBeFloat(ms);
                        hasStageState = (ms.ReadByte() != 0);
                    } else {
                        heldBase = 0f; heldEsaCompensation = 0f; hasStageState = false;
                    }
                    int clipSize = readBeInt(ms);
                    if (clipSize < 1 || clipSize > MAX_CLIP_SNAPSHOT_BYTES) return false;
                    byte[] clipState = new byte[clipSize];
                    if (ms.Read(clipState, 0, clipSize) != clipSize || ms.Position != ms.Length) return false;
                    return clip.Restore(clipState);
                }
            } catch {
                return false;
            }
        }
    }
}
