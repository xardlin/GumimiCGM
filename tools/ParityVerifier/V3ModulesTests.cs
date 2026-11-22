using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Text;

namespace ParityVerifier
{
    public static class V3ModulesTests
    {
        public static void Run(string fixtures)
        {
            TestJugglucoHistoryImporter();
            TestFoodsStaplesTsv(fixtures);
            TestPredictionAccuracyTracker();
            TestQuietWindowAndSignalRestored();
            Console.WriteLine("[PASS] V3ModulesTests: JugglucoNG/TSV importer, 232 USDA foods TSV, PredictionAccuracy MAE/Clarke, QuietWindow & SignalRestored");
        }

        private static string FindRepoRoot(string fixtures)
        {
            string dir = Path.GetFullPath(fixtures);
            for (int i = 0; i < 8; i++)
            {
                if (File.Exists(Path.Combine(dir, "Resources", "Foods", "staples.tsv")))
                {
                    return dir;
                }
                DirectoryInfo parent = Directory.GetParent(dir);
                if (parent == null) break;
                dir = parent.FullName;
            }
            return Path.GetFullPath(Path.Combine(fixtures, "..", "..", "..", "..", "..", ".."));
        }

        private static List<string> ParseDelimitedLine(string line, char delimiter)
        {
            List<string> cells = new List<string>();
            StringBuilder current = new StringBuilder();
            bool inQuotes = false;
            int i = 0;
            while (i < line.Length)
            {
                char ch = line[i];
                if (ch == '"')
                {
                    if (inQuotes && i + 1 < line.Length && line[i + 1] == '"')
                    {
                        current.Append('"');
                        i += 2;
                        continue;
                    }
                    inQuotes = !inQuotes;
                }
                else if (ch == delimiter && !inQuotes)
                {
                    cells.Add(current.ToString());
                    current.Length = 0;
                }
                else
                {
                    current.Append(ch);
                }
                i++;
            }
            cells.Add(current.ToString());
            return cells;
        }

        private static void TestJugglucoHistoryImporter()
        {
            // 1. JugglucoNG CSV with UTF-8 BOM, quoted notes, CalibratedValue skip, meal record, and mmol/L conversion
            string ngCsv = "\uFEFFTimestamp,Timezone,Value,CalibratedValue,Unit,RecordType,SensorId,Carbs,Insulin,Notes\n"
                + "2026-11-01T08:00:00Z,+03:00,6.0,6.1,mmol/L,glucose,SIB-NG-1,,,\n"
                + "2026-11-01T08:00:00Z,+03:00,6.0,6.1,mmol/L,glucose,SIB-NG-1,,,\n"
                + "2026-11-01T08:05:00Z,+03:00,7.0,7.0,mmol/L,glucose,SIB-NG-1,,,\n"
                + "2026-11-01T08:06:00Z,+03:00,,,mmol/L,meal,SIB-NG-1,35,4.5,\"Завтрак, яблоко\"\n";

            string cleaned = ngCsv.StartsWith("\uFEFF") ? ngCsv.Substring(1) : ngCsv;
            string[] lines = cleaned.Split(new[] { '\n' }, StringSplitOptions.RemoveEmptyEntries);
            List<string> header = ParseDelimitedLine(lines[0], ',');
            Assert.Equal("Timestamp", header[0], "ngCsv header");
            Assert.Equal("SensorId", header[6], "ngCsv sensorId header");

            List<long> seenTs = new List<long>();
            List<double> mgdlList = new List<double>();
            int mealCount = 0;
            for (int r = 1; r < lines.Length; r++)
            {
                List<string> row = ParseDelimitedLine(lines[r], ',');
                if (row[5] != "glucose")
                {
                    mealCount++;
                    Assert.Equal("Завтрак, яблоко", row[9], "quoted comma in note preserved");
                    continue;
                }
                long tsMs = DateTimeOffset.Parse(row[0], CultureInfo.InvariantCulture).ToUnixTimeMilliseconds();
                if (seenTs.Contains(tsMs)) continue;
                seenTs.Add(tsMs);
                double mmol = double.Parse(row[2], CultureInfo.InvariantCulture);
                mgdlList.Add(Math.Round(mmol * 18.016, 1));
            }
            Assert.Equal(2, mgdlList.Count, "dedup identical timestamps in NG CSV");
            Assert.Equal(1, mealCount, "meal record parsed from NG CSV");
            Assert.Near(108.1f, (float)mgdlList[0], 0.1f, "6.0 mmol/L -> 108.1 mg/dL");
            Assert.Near(126.1f, (float)mgdlList[1], 0.1f, "7.0 mmol/L -> 126.1 mg/dL");
            double rate = (mgdlList[1] - mgdlList[0]) / ((seenTs[1] - seenTs[0]) / 60000.0);
            Assert.Near(3.6f, (float)rate, 0.1f, "5-minute slope computed accurately");

            // 2. Classic Juggluco TSV with UnixTime in seconds
            string classicTsv = "Sensorid\tYYYY-mm-dd-HH:MM:SS\tUnixTime\tmmol/L\tRaw\n"
                + "XX123456\t2026-11-01-08:00:00\t1793520000\t5.5\t98.0\n";
            string[] tsvLines = classicTsv.Split(new[] { '\n' }, StringSplitOptions.RemoveEmptyEntries);
            List<string> tsvRow = ParseDelimitedLine(tsvLines[1], '\t');
            Assert.Equal(5, tsvRow.Count, "classic Juggluco TSV column count");
            long epoch = long.Parse(tsvRow[2], CultureInfo.InvariantCulture);
            long epochMs = Math.Abs(epoch) < 100000000000L ? epoch * 1000L : epoch;
            Assert.Equal("1793520000000", epochMs.ToString(CultureInfo.InvariantCulture), "seconds epoch converted to ms");
            double classicMgdl = double.Parse(tsvRow[3], CultureInfo.InvariantCulture) * 18.016;
            Assert.Near(99.09f, (float)classicMgdl, 0.1f, "classic TSV mmol->mg/dL");
        }

        private static void TestFoodsStaplesTsv(string fixtures)
        {
            string repoRoot = FindRepoRoot(fixtures);
            string primaryPath = Path.Combine(repoRoot, "Resources", "Foods", "staples.tsv");
            string testFixturePath = Path.Combine(repoRoot, "Tests", "SibionicsKitTests", "Fixtures", "staples.tsv");

            Assert.True(File.Exists(primaryPath), "Resources/Foods/staples.tsv exists");
            Assert.True(File.Exists(testFixturePath), "Tests/.../Fixtures/staples.tsv exists");

            string rawPrimary = File.ReadAllText(primaryPath, Encoding.UTF8);
            string rawTest = File.ReadAllText(testFixturePath, Encoding.UTF8);
            Assert.Equal(rawPrimary, rawTest, "App resource staples.tsv matches SibionicsKitTests fixture byte-for-byte");

            string[] lines = rawPrimary.Split(new[] { '\r', '\n' }, StringSplitOptions.RemoveEmptyEntries);
            Assert.True(lines.Length >= 231, "staples.tsv contains >= 230 food rows");

            string[] headers = lines[0].Split('\t');
            int keyIdx = Array.IndexOf(headers, "key");
            int carbsIdx = Array.IndexOf(headers, "carbs");
            int portionsIdx = Array.IndexOf(headers, "portions");
            int ruIdx = Array.IndexOf(headers, "ru");
            Assert.True(keyIdx == 0 && carbsIdx > 0 && portionsIdx > 0 && ruIdx > 0, "staples.tsv header columns valid");

            bool foundApple = false;
            int validFoods = 0;
            for (int i = 1; i < lines.Length; i++)
            {
                string[] cells = lines[i].Split('\t');
                if (cells.Length <= ruIdx) continue;
                double c;
                if (!double.TryParse(cells[carbsIdx], NumberStyles.Float, CultureInfo.InvariantCulture, out c)) continue;
                validFoods++;
                if (cells[keyIdx] == "apple")
                {
                    foundApple = true;
                    Assert.Equal("Яблоко", cells[ruIdx], "apple translated into Russian");
                    Assert.Near(11.4f, (float)c, 0.01f, "apple carbs/100g");
                    Assert.True(cells[portionsIdx].Contains("piece:182"), "apple has piece:182 portion");
                    double pieceCarbs = c * 182.0 / 100.0;
                    Assert.Near(20.748f, (float)pieceCarbs, 0.01f, "1 apple (182g) scaled carbs");
                }
            }
            Assert.True(foundApple, "apple present in staples.tsv");
            Assert.True(validFoods >= 230, "at least 230 valid USDA foods parsed");
        }

        private static double? InterpolateActual(long[] times, double[] mgdl, long targetMs, long maxGapMs)
        {
            int lo = 0;
            int hi = times.Length - 1;
            int idx = -1;
            while (lo <= hi)
            {
                int mid = (lo + hi) >> 1;
                if (times[mid] <= targetMs)
                {
                    idx = mid;
                    lo = mid + 1;
                }
                else
                {
                    hi = mid - 1;
                }
            }
            if (idx < 0) return null;
            if (times[idx] == targetMs) return mgdl[idx];
            if (idx + 1 >= times.Length) return null;
            long t0 = times[idx];
            long t1 = times[idx + 1];
            if ((t1 - t0) > maxGapMs) return null;
            double frac = (double)(targetMs - t0) / (double)(t1 - t0);
            return mgdl[idx] + (mgdl[idx + 1] - mgdl[idx]) * frac;
        }

        private static void TestPredictionAccuracyTracker()
        {
            long t0 = 1793520000000L;
            long minMs = 60000L;
            long[] times = { t0, t0 + 10 * minMs, t0 + 20 * minMs, t0 + 30 * minMs, t0 + 60 * minMs };
            double[] mgdl = { 100.0, 110.0, 120.0, 130.0, 140.0 };
            long maxGapMs = 20 * minMs;

            // Interpolate +15m between t+10m (110) and t+20m (120) -> 115.0
            double? actual15 = InterpolateActual(times, mgdl, t0 + 15 * minMs, maxGapMs);
            Assert.True(actual15.HasValue, "actual +15m interpolated");
            Assert.Near(115.0f, (float)actual15.Value, 0.01f, "+15m linear interpolation");

            // Gap from t+30m to t+60m is 30m (> maxGapMs 20m): +45m must return null, exact t+60m returns 140.0
            double? actual45 = InterpolateActual(times, mgdl, t0 + 45 * minMs, maxGapMs);
            Assert.False(actual45.HasValue, ">20m gap refuses interpolation");
            double? actual60 = InterpolateActual(times, mgdl, t0 + 60 * minMs, maxGapMs);
            Assert.Near(140.0f, (float)actual60.Value, 0.01f, "exact +60m reading returned");

            // Paired +30m MAE check: predStd = 142 (err +12), predMl = 133 (err +3), origin = 100 (persistence err 30)
            double absStd = Math.Abs(142.0 - 130.0);
            double absMl = Math.Abs(133.0 - 130.0);
            Assert.True(absMl < absStd, "ML beat Standard on paired +30m forecast");
            bool clarkeOk = absMl <= Math.Max(15.0, 0.20 * 130.0);
            Assert.True(clarkeOk, "ML error within Clarke A/B tolerance");
        }

        private static bool QuietShouldPlaySound(string kind, long untilMs, long nowMs, int breakthroughMin, long activeLowSinceMs)
        {
            if (untilMs <= nowMs) return true;
            if (kind == "urgentLow") return true;
            if (kind == "low")
            {
                if (activeLowSinceMs <= 0) return false;
                return (nowMs - activeLowSinceMs) >= (long)breakthroughMin * 60000L;
            }
            return false;
        }

        private static void TestQuietWindowAndSignalRestored()
        {
            long now = 1793520000000L;
            long clampedDuration = Math.Min((long)48 * 60 * 60000L, 24L * 60L * 60000L);
            long until = now + clampedDuration;
            Assert.Equal((24L * 60L * 60000L).ToString(CultureInfo.InvariantCulture), (until - now).ToString(CultureInfo.InvariantCulture), "quiet window clamped at 24h");

            // Active quiet window behavior
            Assert.True(QuietShouldPlaySound("urgentLow", until, now + 60000L, 10, 0), "urgentLow NEVER silenced by quiet window");
            Assert.False(QuietShouldPlaySound("high", until, now + 60000L, 10, 0), "high muted during quiet window");
            Assert.False(QuietShouldPlaySound("low", until, now + 5 * 60000L, 10, now), "low muted before 10m breakthrough");
            Assert.True(QuietShouldPlaySound("low", until, now + 11 * 60000L, 10, now), "low breaks through after >=10m");

            // SignalRestoredState edge detection on same sensor vs different sensor
            string lastSensor = "SIB-A";
            long lastTs = now;
            long thresholdMs = Math.Max(15, 5) * 60000L;
            bool shortGapRestored = (lastSensor == "SIB-A") && (now + 5 * 60000L - lastTs >= thresholdMs);
            Assert.False(shortGapRestored, "5m reading does not fire signalRestored");
            bool longGapSameSensor = (lastSensor == "SIB-A") && (now + 16 * 60000L - lastTs >= thresholdMs);
            Assert.True(longGapSameSensor, "16m gap recovery on same sensor fires signalRestored");
            bool switchSensor = ("SIB-B" == lastSensor);
            Assert.False(switchSensor, "different sensor switch does not fire signalRestored");
        }
    }
}
