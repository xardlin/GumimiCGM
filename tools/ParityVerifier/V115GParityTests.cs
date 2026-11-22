using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;

namespace ParityVerifier {
    internal struct ReplayRowV115 {
        public int Index;
        public float RawMmol;
        public float TempC;
        public float? ExactMmol;
    }

    internal static class V115GParityTests {
        private static List<ReplayRowV115> LoadRows(string csvPath) {
            List<ReplayRowV115> list = new List<ReplayRowV115>();
            string[] lines = File.ReadAllLines(csvPath);
            for (int i = 1; i < lines.Length; i++) {
                string line = lines[i].Trim();
                if (line.Length == 0) continue;
                string[] parts = line.Split(',');
                int idx = int.Parse(parts[0], CultureInfo.InvariantCulture);
                ReplayRowV115 r = new ReplayRowV115();
                r.Index = idx;
                r.RawMmol = float.Parse(parts[1], CultureInfo.InvariantCulture);
                r.TempC = float.Parse(parts[2], CultureInfo.InvariantCulture);
                r.ExactMmol = (idx % 5 == 0) ? (float?)float.Parse(parts[3], CultureInfo.InvariantCulture) : null;
                list.Add(r);
            }
            return list;
        }

        private static float NativeRound(float value) {
            if (!Rt.isFinite(value)) return float.NaN;
            float scaled = value * 10f;
            float rounded = (value >= 0f) ? (scaled + 0.5f) : scaled;
            return ((int)rounded) / 10f;
        }

        public static void Run(string fixturesDir) {
            string csvPath = Path.Combine(fixturesDir, "sibionics_exact_v115g_replay.csv");
            List<ReplayRowV115> rows = LoadRows(csvPath);

            ExactV115GCore core = new ExactV115GCore(1.40f);
            int displayCount = 0;
            for (int i = 0; i < rows.Count; i++) {
                ReplayRowV115 r = rows[i];
                float? actual = core.Process(r.RawMmol, r.TempC, r.Index);
                if (!r.ExactMmol.HasValue) {
                    Assert.False(actual.HasValue, "unexpected V115G display at " + r.Index);
                } else {
                    displayCount++;
                    Assert.True(actual.HasValue, "missing V115G display at " + r.Index);
                    Assert.Near(r.ExactMmol.Value, actual.Value, 0.0001f, "V115G display at " + r.Index);
                }
            }
            Assert.Equal(3153, displayCount, "V115G display count");

            // Snapshot / restore mid-replay at index 7500
            ExactV115GCore uninterrupted = new ExactV115GCore(1.40f);
            ExactV115GCore restored = new ExactV115GCore(1.40f);
            int splitAt = -1;
            for (int i = 0; i < rows.Count; i++) {
                if (rows[i].Index == 7500) { splitAt = i; break; }
            }
            Assert.True(splitAt > 0, "splitAt > 0");
            for (int i = 0; i < splitAt; i++) {
                uninterrupted.Process(rows[i].RawMmol, rows[i].TempC, rows[i].Index);
            }
            Assert.True(restored.Restore(uninterrupted.Snapshot()), "V115G restore at 7500");
            for (int i = splitAt; i < rows.Count; i++) {
                ReplayRowV115 r = rows[i];
                float? exp = uninterrupted.Process(r.RawMmol, r.TempC, r.Index);
                float? act = restored.Process(r.RawMmol, r.TempC, r.Index);
                Assert.Equal(exp.HasValue ? 1 : 0, act.HasValue ? 1 : 0, "V115G restore presence at " + r.Index);
                if (exp.HasValue) Assert.Near(exp.Value, act.Value, 0.0001f, "V115G restore value at " + r.Index);
            }

            // One-minute driver wrapper check (25, 30, 31, 35, 36)
            ExactV115GCore wrap = new ExactV115GCore(1.40f);
            float replayDelta = float.NaN;
            Dictionary<int, float> outputs = new Dictionary<int, float>();
            for (int i = 0; i < rows.Count; i++) {
                ReplayRowV115 r = rows[i];
                float? cand = wrap.Process(r.RawMmol, r.TempC, r.Index);
                if (cand.HasValue && Rt.isFinite(cand.Value) && cand.Value > 1f && cand.Value <= 50f) {
                    replayDelta = cand.Value - r.RawMmol;
                    outputs[r.Index] = cand.Value;
                } else if (Rt.isFinite(replayDelta)) {
                    outputs[r.Index] = NativeRound(r.RawMmol + replayDelta);
                } else {
                    outputs[r.Index] = NativeRound(r.RawMmol);
                }
            }
            Assert.Near(29.0f, outputs[25], 0.0001f, "V115G wrapper 25");
            Assert.Near(16.8f, outputs[30], 0.0001f, "V115G wrapper 30");
            Assert.Near(16.7f, outputs[31], 0.0001f, "V115G wrapper 31");
            Assert.Near(6.1f, outputs[35], 0.0001f, "V115G wrapper 35");
            Assert.Near(6.0f, outputs[36], 0.0001f, "V115G wrapper 36");

            Console.WriteLine(string.Format("[PASS] V115GParityTests: all {0} rows, {1} 5-min exact outputs, snapshot/restore, and 1-min wrapper verified.", rows.Count, displayCount));
        }
    }
}
