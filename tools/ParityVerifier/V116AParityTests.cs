using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;

namespace ParityVerifier {
    internal static class Assert {
        public static void True(bool cond, string msg) {
            if (!cond) throw new Exception("Assert.True failed: " + msg);
        }
        public static void False(bool cond, string msg) {
            if (cond) throw new Exception("Assert.False failed: " + msg);
        }
        public static void Equal(string expected, string actual, string msg) {
            if (!string.Equals(expected, actual, StringComparison.Ordinal)) {
                throw new Exception(string.Format("Assert.Equal failed ({0}): expected '{1}', got '{2}'", msg, expected, actual));
            }
        }
        public static void Equal(int expected, int actual, string msg) {
            if (expected != actual) {
                throw new Exception(string.Format("Assert.Equal failed ({0}): expected {1}, got {2}", msg, expected, actual));
            }
        }
        public static void Near(float expected, float actual, float tol, string msg) {
            if (float.IsNaN(actual) || Math.Abs(expected - actual) > tol) {
                throw new Exception(string.Format("Assert.Near failed ({0}): expected {1}, got {2} (tol {3})", msg, expected, actual, tol));
            }
        }
        public static void BytesEqual(byte[] expected, byte[] actual, string msg) {
            if (expected.Length != actual.Length) {
                throw new Exception(string.Format("Assert.BytesEqual len mismatch ({0}): {1} vs {2}", msg, expected.Length, actual.Length));
            }
            for (int i = 0; i < expected.Length; i++) {
                if (expected[i] != actual[i]) {
                    throw new Exception(string.Format("Assert.BytesEqual mismatch at {0} ({1}): {2:X2} vs {3:X2}", i, msg, expected[i], actual[i]));
                }
            }
        }
    }

    internal struct StartupRow {
        public int Index;
        public float RawMmol;
        public float TempC;
        public float ExactMmol;
    }

    internal static class V116AParityTests {
        private static List<StartupRow> LoadStartupRows(string csvPath) {
            List<StartupRow> list = new List<StartupRow>();
            string[] lines = File.ReadAllLines(csvPath);
            for (int i = 1; i < lines.Length; i++) {
                string line = lines[i].Trim();
                if (line.Length == 0) continue;
                string[] parts = line.Split(',');
                StartupRow r = new StartupRow();
                r.Index = int.Parse(parts[0], CultureInfo.InvariantCulture);
                r.RawMmol = float.Parse(parts[1], CultureInfo.InvariantCulture);
                r.TempC = float.Parse(parts[2], CultureInfo.InvariantCulture);
                r.ExactMmol = float.Parse(parts[3], CultureInfo.InvariantCulture);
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
            string csvPath = Path.Combine(fixturesDir, "sibionics_exact_v116a_startup.csv");
            List<StartupRow> rows = LoadStartupRows(csvPath);
            ExactV116ACore core = new ExactV116ACore(1.44f);

            Dictionary<int, string> expectedHashes = new Dictionary<int, string>();
            expectedHashes[1] = "c2fec42883fbfcab";
            expectedHashes[2] = "f6b369ff13fd358e";
            expectedHashes[5] = "0433deef56d902b4";
            expectedHashes[50] = "36626f30fef1722b";
            expectedHashes[80] = "b3c3dfb7bf444718";
            expectedHashes[85] = "7e05a7636421942d";
            expectedHashes[100] = "d825ee49e926eae3";

            for (int i = 0; i < rows.Count; i++) {
                StartupRow row = rows[i];
                float? actual = core.Process(row.RawMmol, row.TempC, row.Index);
                if (row.ExactMmol == 0f) {
                    Assert.False(actual.HasValue, "unexpected V116A display at " + row.Index);
                } else {
                    Assert.True(actual.HasValue, "missing V116A display at " + row.Index);
                    Assert.Near(row.ExactMmol, actual.Value, 0.0001f, "V116A display at " + row.Index);
                }
                string expectedHash;
                if (expectedHashes.TryGetValue(row.Index, out expectedHash)) {
                    Assert.Equal(expectedHash, core.StateHash(), "V116A native state at " + row.Index);
                }
            }

            // Snapshot / restore parity at index 70
            ExactV116ACore uninterrupted = new ExactV116ACore(1.44f);
            ExactV116ACore restored = new ExactV116ACore(1.44f);
            int idx = 0;
            for (; idx < rows.Count && rows[idx].Index <= 70; idx++) {
                uninterrupted.Process(rows[idx].RawMmol, rows[idx].TempC, rows[idx].Index);
            }
            byte[] snap = uninterrupted.Snapshot();
            Assert.True(restored.Restore(snap), "V116A restore at 70");
            for (; idx < rows.Count; idx++) {
                StartupRow r = rows[idx];
                float? a = uninterrupted.Process(r.RawMmol, r.TempC, r.Index);
                float? b = restored.Process(r.RawMmol, r.TempC, r.Index);
                Assert.Equal(a.HasValue ? 1 : 0, b.HasValue ? 1 : 0, "presence after restore " + r.Index);
                if (a.HasValue) Assert.Near(a.Value, b.Value, 0.00001f, "value after restore " + r.Index);
                Assert.Equal(uninterrupted.StateHash(), restored.StateHash(), "state hash after restore " + r.Index);
            }

            // Wrapper delta carry test (indices 80, 81, 84, 85)
            ExactV116ACore wrapCore = new ExactV116ACore(1.44f);
            float replayDelta = float.NaN;
            Dictionary<int, float> wrapOutputs = new Dictionary<int, float>();
            for (int i = 0; i < rows.Count; i++) {
                StartupRow r = rows[i];
                float? cand = wrapCore.Process(r.RawMmol, r.TempC, r.Index);
                if (cand.HasValue && Rt.isFinite(cand.Value) && cand.Value > 1f && cand.Value <= 50f) {
                    replayDelta = cand.Value - r.RawMmol;
                    wrapOutputs[r.Index] = cand.Value;
                } else if (Rt.isFinite(replayDelta)) {
                    wrapOutputs[r.Index] = NativeRound(r.RawMmol + replayDelta);
                } else {
                    wrapOutputs[r.Index] = NativeRound(r.RawMmol);
                }
            }
            Assert.Near(4.0f, wrapOutputs[80], 0.0001f, "wrapper index 80");
            Assert.Near(3.9f, wrapOutputs[81], 0.0001f, "wrapper index 81");
            Assert.Near(3.7f, wrapOutputs[84], 0.0001f, "wrapper index 84");
            Assert.Near(3.8f, wrapOutputs[85], 0.0001f, "wrapper index 85");

            Console.WriteLine("[PASS] V116AParityTests: all 100 startup rows, all 7 64-bit FNV-1a state hashes, snapshot/restore, and delta wrapper verified.");
        }
    }
}
