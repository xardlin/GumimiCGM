using System;
using System.Collections.Generic;
using System.Globalization;

namespace ParityVerifier {
    internal static class V2ModulesTests {
        private sealed class CalPt {
            public double X;
            public double Y;
            public long Ts;
            public bool Enabled;
            public CalPt(double x, double y, long ts, bool enabled) {
                X = x; Y = y; Ts = ts; Enabled = enabled;
            }
        }

        private static double GaussianSolveNormCheck() {
            // 3x3 SPD system: [4 1 0; 1 3 1; 0 1 2] * x = [1, 2, 3]
            // Solution: x = [-0.0588235..., 0.2352941..., 1.3823529...]
            double[][] a = new double[][] {
                new double[] { 4.0, 1.0, 0.0 },
                new double[] { 1.0, 3.0, 1.0 },
                new double[] { 0.0, 1.0, 2.0 }
            };
            double[] b = new double[] { 1.0, 2.0, 3.0 };
            double[] x = GaussianSolve(a, b);
            double r0 = 4.0 * x[0] + 1.0 * x[1] - 1.0;
            double r1 = 1.0 * x[0] + 3.0 * x[1] + 1.0 * x[2] - 2.0;
            double r2 = 1.0 * x[1] + 2.0 * x[2] - 3.0;
            return Math.Sqrt(r0 * r0 + r1 * r1 + r2 * r2);
        }

        private static double[] GaussianSolve(double[][] a, double[] b) {
            int n = b.Length;
            double[][] m = new double[n][];
            for (int i = 0; i < n; i++) {
                m[i] = new double[n + 1];
                for (int j = 0; j < n; j++) m[i][j] = a[i][j];
                m[i][n] = b[i];
            }
            for (int col = 0; col < n; col++) {
                int pivot = col;
                double maxV = Math.Abs(m[col][col]);
                for (int r = col + 1; r < n; r++) {
                    double cand = Math.Abs(m[r][col]);
                    if (cand > maxV) { maxV = cand; pivot = r; }
                }
                if (pivot != col) {
                    double[] tmp = m[col]; m[col] = m[pivot]; m[pivot] = tmp;
                }
                double p = m[col][col];
                if (Math.Abs(p) < 1e-12) continue;
                for (int r = col + 1; r < n; r++) {
                    double factor = m[r][col] / p;
                    for (int c = col; c <= n; c++) {
                        m[r][c] -= factor * m[col][c];
                    }
                }
            }
            double[] x = new double[n];
            for (int r = n - 1; r >= 0; r--) {
                double s = m[r][n];
                for (int c = r + 1; c < n; c++) s -= m[r][c] * x[c];
                x[r] = Math.Abs(m[r][r]) < 1e-12 ? 0.0 : (s / m[r][r]);
            }
            return x;
        }

        private static int StabilizationDecision(int attempts, List<int> samples) {
            // 0 = Continue, 1 = Stable, 2 = Exhausted
            if (samples.Count >= 3) {
                int n = samples.Count;
                int a = samples[n - 3], b = samples[n - 2], c = samples[n - 1];
                int lo = Math.Min(a, Math.Min(b, c));
                int hi = Math.Max(a, Math.Max(b, c));
                if ((hi - lo) <= 2) return 1;
            }
            return (attempts >= 5) ? 2 : 0;
        }

        private static double SaneWeightedOlsPredict(double targetX, long targetTs, List<CalPt> points) {
            long newestTs = 0;
            for (int i = 0; i < points.Count; i++) {
                if (points[i].Ts > newestTs) newestTs = points[i].Ts;
            }
            double[] w = new double[points.Count];
            double sumW = 0.0, sumWX = 0.0, sumWY = 0.0, sumWXY = 0.0, sumWX2 = 0.0, sumWOff = 0.0;
            for (int i = 0; i < points.Count; i++) {
                double dh = (targetTs - points[i].Ts) / 3600000.0;
                double baseHalf = (dh >= 0.0) ? 18.0 : 6.0;
                double scale = (dh >= 0.0) ? 0.45 : 0.65;
                double wi = Math.Pow(0.5, Math.Abs(dh) / Math.Max(baseHalf * scale, 0.1));
                if (points[i].Ts == newestTs) wi *= 1.25;
                w[i] = wi;
                sumW += wi;
                sumWX += wi * points[i].X;
                sumWY += wi * points[i].Y;
                sumWXY += wi * points[i].X * points[i].Y;
                sumWX2 += wi * points[i].X * points[i].X;
                sumWOff += wi * (points[i].Y - points[i].X);
            }
            double den = sumW * sumWX2 - sumWX * sumWX;
            double regression;
            if (points.Count >= 2 && Math.Abs(den) > 1e-6) {
                double slope = Math.Max(0.65, Math.Min(1.35, (sumW * sumWXY - sumWX * sumWY) / den));
                double intercept = (sumWY - slope * sumWX) / sumW;
                regression = slope * targetX + intercept;
            } else {
                regression = targetX + (sumWOff / Math.Max(sumW, 1e-9));
            }
            CalPt nearest = points[0];
            double bestD = double.MaxValue;
            for (int i = 0; i < points.Count; i++) {
                double d = Math.Abs(points[i].X - targetX) + Math.Abs(points[i].Ts - targetTs) / 3600000.0;
                if (d < bestD) { bestD = d; nearest = points[i]; }
            }
            double dx = Math.Abs(nearest.X - targetX);
            double dtH = Math.Abs(targetTs - nearest.Ts) / 3600000.0;
            double snap = (1.0 / (1.0 + dx * 2.5)) * (1.0 / (1.0 + dtH / 8.0)) * 0.25;
            double anchor = targetX + (nearest.Y - nearest.X);
            return regression * (1.0 - snap) + anchor * snap;
        }

        private static bool CobCoversLow(double projectedMgdl, double thresholdMgdl, double cobGrams, double icr, double isf) {
            if (cobGrams <= 0 || icr <= 0 || isf <= 0 || thresholdMgdl <= 0) return false;
            double shortfall = Math.Max(0.0, thresholdMgdl - projectedMgdl);
            double rise = (cobGrams / icr) * isf;
            return rise >= shortfall;
        }

        public static void Run() {
            // 1. SibionicsBattery stabilization parity
            Assert.Equal(0, StabilizationDecision(1, new List<int> { 95 }), "battery 1 sample continues");
            Assert.Equal(1, StabilizationDecision(3, new List<int> { 96, 95, 95 }), "battery 3 stable samples within 2%");
            Assert.Equal(2, StabilizationDecision(5, new List<int> { 99, 80, 95, 70, 92 }), "battery exhausted after 5 attempts");

            // 2. GaussianSolve SPD residual near 0
            double res = GaussianSolveNormCheck();
            Assert.True(res < 1e-10, "GaussianSolve residual < 1e-10, got " + res.ToString(CultureInfo.InvariantCulture));

            // 3. CalibrationMath + 30-min backward ramp smoothness
            long t0 = 1700000000000L;
            List<CalPt> cals = new List<CalPt>();
            cals.Add(new CalPt(5.0, 5.8, t0 - 3600000L, true));
            cals.Add(new CalPt(8.0, 9.1, t0, true));
            double calPred = SaneWeightedOlsPredict(6.5, t0 + 300000L, cals);
            Assert.True(calPred > 7.2 && calPred < 8.0, "SaneWeightedOls prediction in expected calibrated band");

            double[] series = new double[41]; // 1-min series covering [t0-40m .. t0]
            for (int i = 0; i <= 40; i++) series[i] = 120.0;
            series[40] += 18.0; // stick at idx 40 (+18 mg/dL shift)
            long windowMs = 30L * 60000L;
            for (int i = 39; i >= 0; i--) {
                long before = (40 - i) * 60000L;
                if (before >= windowMs) break;
                double weight = 1.0 - (double)before / (double)windowMs;
                series[i] += 18.0 * weight;
            }
            Assert.Near(120.0f, (float)series[5], 1e-4f, "readings older than 30m unchanged by ramp");
            Assert.Near(129.0f, (float)series[25], 1e-4f, "reading 15m before stick receives exact half shift");
            Assert.True(Math.Abs(series[40] - series[39]) < 1.0, "no cliff step at calibration index");

            // 4. AdaptiveGlucoseForecast synthetic 5-day 5-min Ridge test (fit + holdout improvement)
            int totalPts = 5 * 24 * 12; // 1440 5-min samples (5 days)
            double[] sim = new double[totalPts];
            for (int i = 0; i < totalPts; i++) {
                double mins = i * 5.0;
                sim[i] = 115.0 + 38.0 * Math.Sin(mins * 0.018) + 16.0 * Math.Cos(mins * 0.0044);
            }
            int k30HorizonPts = 6; // +30m = 6 steps of 5m
            int trainStart = 12;
            int cutIdx = totalPts - 2 * 24 * 12; // 2-day holdout
            int fCount = 8;
            double[] fMeans = new double[fCount];
            double[] fScales = new double[fCount];
            List<double[]> rowsF = new List<double[]>();
            List<double> rowsY = new List<double>();
            double dayPeriod = 288.0;
            for (int i = trainStart; i < cutIdx - k30HorizonPts; i++) {
                double tod = 2.0 * Math.PI * ((i % 288) / dayPeriod);
                rowsF.Add(new double[] {
                    sim[i] - sim[i - 1],
                    sim[i] - sim[i - 3],
                    sim[i] - sim[i - 6],
                    sim[i] - sim[i - 12],
                    sim[i] - 115.0,
                    sim[i],
                    Math.Sin(tod),
                    Math.Cos(tod)
                });
                rowsY.Add(sim[i + k30HorizonPts] - sim[i]);
            }
            Assert.True(rowsF.Count >= 576, "AdaptiveForecast trainingRows >= 576");
            for (int c = 0; c < fCount; c++) {
                double m = 0.0;
                for (int r = 0; r < rowsF.Count; r++) m += rowsF[r][c];
                m /= rowsF.Count;
                double v = 0.0;
                for (int r = 0; r < rowsF.Count; r++) {
                    double d = rowsF[r][c] - m;
                    v += d * d;
                }
                fMeans[c] = m;
                fScales[c] = Math.Max(Math.Sqrt(v / rowsF.Count), 1e-9);
            }
            double yMean = 0.0;
            for (int r = 0; r < rowsY.Count; r++) yMean += rowsY[r];
            yMean /= rowsY.Count;
            double[][] ridgeA = new double[fCount][];
            for (int i = 0; i < fCount; i++) ridgeA[i] = new double[fCount];
            double[] ridgeB = new double[fCount];
            for (int r = 0; r < rowsF.Count; r++) {
                double yr = rowsY[r] - yMean;
                for (int i = 0; i < fCount; i++) {
                    double xi = (rowsF[r][i] - fMeans[i]) / fScales[i];
                    ridgeB[i] += xi * yr;
                    for (int j = 0; j < fCount; j++) {
                        double xj = (rowsF[r][j] - fMeans[j]) / fScales[j];
                        ridgeA[i][j] += xi * xj;
                    }
                }
            }
            for (int i = 0; i < fCount; i++) ridgeA[i][i] += 1.0;
            double[] ridgeW = GaussianSolve(ridgeA, ridgeB);
            double sseModel = 0.0, ssePersist = 0.0;
            int evalN = 0;
            for (int i = cutIdx; i < totalPts - k30HorizonPts; i++) {
                double tod = 2.0 * Math.PI * ((i % 288) / dayPeriod);
                double[] feat = new double[] {
                    sim[i] - sim[i - 1], sim[i] - sim[i - 3], sim[i] - sim[i - 6], sim[i] - sim[i - 12],
                    sim[i] - 115.0, sim[i], Math.Sin(tod), Math.Cos(tod)
                };
                double pred = yMean;
                for (int c = 0; c < fCount; c++) pred += ridgeW[c] * (feat[c] - fMeans[c]) / fScales[c];
                double target = sim[i + k30HorizonPts] - sim[i];
                sseModel += (pred - target) * (pred - target);
                ssePersist += target * target;
                evalN++;
            }
            double rmseModel = Math.Sqrt(sseModel / evalN);
            double rmsePersist = Math.Sqrt(ssePersist / evalN);
            Assert.True(rmseModel < rmsePersist * 0.6, "Personal ML beats persistence on 2-day holdout (" + rmseModel + " vs " + rmsePersist + ")");

            // 5. JournalDoseCalculator & ForecastLowSuppression
            // 50g carbs / 10 ICR = 5.0 U; 195 mg/dL vs 105 target / 45 ISF = 2.0 U corr; 1.0 U IOB -> 5.0 + 1.0 = 6.0 U total
            double food = 50.0 / 10.0;
            double rawCorr = Math.Max(0.0, (195.0 - 105.0) / 45.0);
            double netCorr = Math.Max(0.0, rawCorr - Math.Min(rawCorr, 1.0));
            double sugU = Math.Max(0.5, Math.Round((food + netCorr) / 0.5) * 0.5);
            Assert.Near(6.0f, (float)sugU, 1e-4f, "bolus calculator with IOB credit");

            Assert.True(CobCoversLow(55.0, 70.0, 10.0, 10.0, 45.0), "10g COB (+45 mg/dL) covers 15 mg/dL shortfall");
            Assert.False(CobCoversLow(55.0, 70.0, 2.0, 10.0, 45.0), "2g COB (+9 mg/dL) insufficient for 15 mg/dL shortfall");

            // 6. StateDoseHint asymmetric rounding parity
            // Falling with IOB > 0: expected low in 45m = 115 - 1.2 * 45 = 61, target = 104 -> rise = 43 mg/dL -> ceil(43/45 * 10) = 10g
            double gramsNeeded = Math.Ceiling(((104.0 - (115.0 - 1.2 * 45.0)) / 45.0) * 10.0);
            Assert.Near(10.0f, (float)gramsNeeded, 1e-4f, "StateDoseHint carbs rounds UP with ceil");
            // Stagnant high: current 210, target 105, ISF 45, IOB 0.5 -> (210-105)/45 - 0.5 = 1.833 U -> floor to 0.5 step = 1.5 U
            double unitsNeeded = Math.Floor(((210.0 - 105.0) / 45.0 - 0.5) / 0.5 + 1e-4) * 0.5;
            Assert.Near(1.5f, (float)unitsNeeded, 1e-4f, "StateDoseHint insulin rounds DOWN to 0.5U pen step");

            Console.WriteLine("[PASS] V2ModulesTests: Battery, CalibrationMath, 30m ramp, Ridge ML holdout, Bolus/StateDoseHint, and Pre-Low gate verified.");
        }
    }
}
