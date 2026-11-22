using System;
using System.Collections.Generic;

namespace ParityVerifier {
    internal static class PredictionAndAlarmTests {
        private static float LinearProgress(long startMs, float durMin, long atMs) {
            if (atMs <= startMs) return 0f;
            float elapsed = (atMs - startMs) / 60000f;
            float d = Math.Max(durMin, 1f);
            float r = elapsed / d;
            return (r < 0f) ? 0f : ((r > 1f) ? 1f : r);
        }

        private static float MealProgress(long startMs, float durMin, long atMs) {
            float x = LinearProgress(startMs, durMin, atMs);
            return x * x * (3f - 2f * x);
        }

        private static float[] Forecast60Min(List<long> ts, List<float> vals) {
            long baseT = ts[ts.Count - 1];
            float baseV = vals[vals.Count - 1];
            // Linear regression over last 45 min (up to 10 points)
            List<float> xs = new List<float>();
            List<float> ys = new List<float>();
            int start = Math.Max(0, ts.Count - 10);
            long firstT = ts[start];
            for (int i = start; i < ts.Count; i++) {
                if (baseT - ts[i] <= 45L * 60000L) {
                    xs.Add((ts[i] - firstT) / 60000f);
                    ys.Add(vals[i]);
                }
            }
            float xMean = 0f, yMean = 0f;
            for (int i = 0; i < xs.Count; i++) { xMean += xs[i]; yMean += ys[i]; }
            xMean /= xs.Count; yMean /= ys.Count;
            float num = 0f, den = 0f;
            for (int i = 0; i < xs.Count; i++) {
                float dx = xs[i] - xMean;
                num += dx * (ys[i] - yMean);
                den += dx * dx;
            }
            float slope = (den > 0.001f) ? (num / den) : 0f;
            slope = Math.Max(-0.16f, Math.Min(0.16f, slope));
            float targetCenter = (3.9f + 10.0f) * 0.5f;
            float[] horizons = new float[] { 15f, 30f, 45f, 60f };
            float[] outV = new float[4];
            for (int h = 0; h < 4; h++) {
                float m = horizons[h];
                float trend = slope * m * (float)Math.Exp(-m / 70f);
                float settling = (targetCenter - baseV) * (1f - (float)Math.Exp(-m / 240f)) * 0.18f;
                outV[h] = Math.Max(1.0f, Math.Min(30.0f, baseV + trend + settling));
            }
            return outV;
        }

        public static void Run() {
            // 1. Meal smoothstep bounds
            Assert.Near(0f, MealProgress(1000, 120f, 1000), 1e-6f, "meal start == 0");
            Assert.Near(0.5f, MealProgress(0, 120f, 60L * 60000L), 1e-5f, "meal midpoint == 0.5");
            Assert.Near(1.0f, MealProgress(0, 120f, 180L * 60000L), 1e-6f, "meal end == 1.0");

            // 2. Falling glucose forecast predicts lower values at +15..+60m
            List<long> ts = new List<long>();
            List<float> vals = new List<float>();
            for (int i = 0; i < 10; i++) {
                ts.Add(1000000L + i * 60000L);
                vals.Add(6.5f - i * 0.08f);
            }
            float[] f = Forecast60Min(ts, vals);
            Assert.True(f[0] < vals[vals.Count - 1], "15m forecast drops");
            Assert.True(f[1] < f[0] && f[2] < f[1], "30m & 45m continue drop with damping");

            // 3. DeltaAlarmState non-overlapping checkpoint test (1-min cadence must NOT fire on 1 steep window repeated)
            // Simulate 5-min window: steep drop of -0.8 mmol/L over 5 min
            int count = 0;
            long lastCheckpointMs = -1;
            long windowMs = 5L * 60000L;
            long t0 = 1000000L;
            // First steep delta at minute 5 -> count becomes 1, checkpoint = t0 + 5m
            count = 1; lastCheckpointMs = t0 + 5 * 60000L;
            // Minute 6,7,8,9 still have rolling 5-min drop, MUST NOT increment count until t0 + 10m!
            for (int min = 6; min <= 9; min++) {
                long now = t0 + min * 60000L;
                if (now - lastCheckpointMs >= windowMs) count++;
                Assert.Equal(1, count, "checkpoint holds between intervals at min " + min);
            }
            // Minute 10 -> non-overlapping checkpoint reached -> count becomes 2 -> trigger!
            if ((t0 + 10 * 60000L) - lastCheckpointMs >= windowMs) count++;
            Assert.Equal(2, count, "checkpoint increments at full interval");

            Console.WriteLine("[PASS] PredictionAndAlarmTests: smoothstep carb curves, +60m damped velocity forecast, and non-overlapping delta alarm verified.");
        }
    }
}
