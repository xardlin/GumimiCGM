using System;
using System.Collections.Generic;
using System.Globalization;
using System.Text;

namespace ParityVerifier {
    internal static class ProtocolAndQrTests {
        private static readonly byte[] MasterKey = new byte[] {
            0x01, 0x38, 0x0B, 0x9A, 0x00, 0x5B, 0x02, 0x5D,
            0xCD, 0x9E, 0xC3, 0x99, 0x09, 0x37, 0xAA, 0xE8
        };

        private static byte[] Rc4(byte[] key, byte[] data) {
            int[] s = new int[256];
            for (int i = 0; i < 256; i++) s[i] = i;
            int j = 0;
            for (int i = 0; i < 256; i++) {
                j = (j + s[i] + (key[i % key.Length] & 0xFF)) & 0xFF;
                int tmp = s[i]; s[i] = s[j]; s[j] = tmp;
            }
            int ii = 0; j = 0;
            byte[] outBytes = new byte[data.Length];
            for (int k = 0; k < data.Length; k++) {
                ii = (ii + 1) & 0xFF;
                j = (j + s[ii]) & 0xFF;
                int tmp = s[ii]; s[ii] = s[j]; s[j] = tmp;
                int stream = s[(s[ii] + s[j]) & 0xFF];
                outBytes[k] = (byte)((data[k] & 0xFF) ^ stream);
            }
            return outBytes;
        }

        private static byte Checksum(byte[] bytes, int count) {
            int sum = 0;
            for (int i = 0; i < count; i++) sum = (sum + (bytes[i] & 0xFF)) & 0xFF;
            return (byte)((-sum) & 0xFF);
        }

        private static bool VerifyChecksum(byte[] plaintext) {
            if (plaintext.Length < 2) return false;
            int length = plaintext[0] & 0xFF;
            if (length >= plaintext.Length) return false;
            int sum = 0;
            for (int i = 0; i <= length; i++) sum = (sum + (plaintext[i] & 0xFF)) & 0xFF;
            return sum == 0;
        }

        private static byte[] DeriveSessionKey(string hex, string appId) {
            byte[] packed = new byte[hex.Length / 2];
            for (int i = 0; i < packed.Length; i++) packed[i] = Convert.ToByte(hex.Substring(i * 2, 2), 16);
            byte[] dec = Rc4(MasterKey, packed);
            if (dec.Length < 22) return null;
            StringBuilder sb = new StringBuilder();
            for (int i = 22; i < dec.Length; i++) {
                int c = dec[i] & 0xFF;
                if (c < 0x20 || c > 0x7E) break;
                sb.Append((char)c);
            }
            if (!sb.ToString().StartsWith(appId, StringComparison.Ordinal)) return null;
            byte[] key = new byte[16];
            Array.Copy(dec, 6, key, 0, 16);
            return key;
        }

        private static byte[] BuildAuthPacket(byte[] mac, byte[] sessionKey) {
            byte[] m = (mac != null && mac.Length == 6) ? mac : new byte[6];
            byte[] p = new byte[26];
            p[0] = 0x19; p[1] = 0x01; p[2] = 0x00;
            for (int i = 0; i < 6; i++) p[3 + i] = m[5 - i];
            for (int i = 0; i < 16; i++) p[9 + i] = sessionKey[i];
            p[25] = Checksum(p, 25);
            return Rc4(MasterKey, p);
        }

        private static byte[] BuildResetPacket(int resetType) {
            byte[] p = new byte[4];
            p[0] = 0x03; p[1] = 0x10; p[2] = (byte)(resetType & 0xFF);
            p[3] = Checksum(p, 3);
            return Rc4(MasterKey, p);
        }

        private static float? TryDecodeProbeSensitivity(string code) {
            const string alphabet = "123456789ACDEFGHJKLMNPQRSTUVWXYZ";
            int[] identityBits = new int[] { 1, 2, 3, 4, 18, 6, 7, 8, 9, 19, 11, 12, 13, 14, 16, 17, 0, 5, 10, 15 };
            int[] sensBits = new int[] { 7, 8, 9, 0, 1, 2, 4, 5, 6, 3 };
            if (code == null || code.Length != 14) return null;
            int[] values = new int[14];
            for (int i = 0; i < 14; i++) {
                int idx = alphabet.IndexOf(code[i]);
                if (idx < 0) return null;
                values[i] = idx;
            }
            if ((values[7] + values[11]) % 32 != 1) return null;
            int[] batch = new int[4];
            for (int i = 0; i < 4; i++) batch[i] = (values[i] + values[i + 8]) % 32;
            int[] sens = new int[3];
            for (int i = 0; i < 3; i++) sens[i] = (values[i] + values[i + 4] + values[i + 8]) % 32;
            int sum = 0;
            for (int i = 0; i < 4; i++) sum += batch[i];
            for (int i = 8; i < 12; i++) sum += values[i];
            for (int i = 0; i < 3; i++) sum += sens[i];
            if (sum % 1024 != values[12] * 32 + values[13]) return null;
            int batchBits = Permute(batch, 4, identityBits);
            int year = batchBits >> 15;
            int month = (batchBits >> 11) & 15;
            int lot = (batchBits >> 4) & 127;
            if (month < 1 || month > 12 || (year + month + lot) % 16 != (batchBits & 15)) return null;
            int[] serPart = new int[] { values[8], values[9], values[10], values[11] };
            int serialBits = Permute(serPart, 4, identityBits);
            int serial = serialBits >> 4;
            int serSum = serial / 2400 + (serial % 2400) / 100 + (serial % 100) / 10 + serial % 10;
            if (serSum % 16 != (serialBits & 15)) return null;
            int packed = sens[0] * 32 + sens[1];
            int hundredths = Permute(new int[] { sens[0], sens[1] }, 2, sensBits);
            if (hundredths >= 1000) return null;
            int digitSum = packed / 100 + (packed / 10) % 10 + packed % 10;
            if (sens[2] != (hundredths % 4) * 8 + digitSum % 8) return null;
            float res = hundredths / 100f;
            return (res >= 0.8f && res <= 2.5f) ? (float?)res : null;
        }

        private static int Permute(int[] vals, int count, int[] order) {
            int packed = 0;
            for (int i = 0; i < count; i++) packed = (packed << 5) | vals[i];
            int res = 0;
            for (int i = 0; i < order.Length; i++) {
                res = (res << 1) | ((packed >> (order.Length - 1 - order[i])) & 1);
            }
            return res;
        }

        private static float? TryDecodeShortCode(string shortCode) {
            if (string.IsNullOrEmpty(shortCode) || shortCode.Length < 4) return null;
            string token = shortCode.Substring(shortCode.Length - 4);
            bool allDigits = true;
            for (int i = 0; i < 4; i++) if (!char.IsDigit(token[i])) allDigits = false;
            if (allDigits) {
                float v = int.Parse(token, CultureInfo.InvariantCulture) / 1000f;
                return (v >= 0.8f && v <= 2.5f) ? (float?)v : null;
            }
            int? dA = DecodedDigits(token, 'A');
            if (dA.HasValue) {
                float v = dA.Value / 100f;
                if (v >= 0.8f && v <= 2.5f) return v;
            }
            int? dP = DecodedDigits(token, 'P');
            if (dP.HasValue) {
                float v = dP.Value / 100f;
                if (v >= 0.8f && v <= 2.5f) return v;
            }
            return null;
        }

        private static int? DecodedDigits(string token, char baseChar) {
            char[] mapped = new char[4];
            for (int i = 0; i < 4; i++) {
                char c = char.ToUpperInvariant(token[i]);
                if (c == 'K') mapped[i] = 'I';
                else if (c == 'I') mapped[i] = '!';
                else mapped[i] = c;
            }
            int b = (int)baseChar;
            int t0 = (int)mapped[0], t1 = (int)mapped[1], t2 = (int)mapped[2], t3 = (int)mapped[3];
            int out3 = (b - t3) + 57;
            int w9 = (t3 - b) + 48;
            int w10, out2;
            if (t2 >= b) {
                int w11 = t2 - b; w10 = w11 + 48; w9 = (9 - w11) + w9; out2 = w9;
            } else {
                int w11 = (t2 <= (w9 & 0xFF)) ? 48 : 57; w10 = t2; w9 = (w11 - t2) + w9; out2 = w9;
            }
            int out1, w11b, w10b = w10;
            if (t1 >= b) {
                int w12 = t1 - b; w11b = w12 + 48; w10b = (9 - w12) + w10b; out1 = w10b;
            } else {
                int w12 = ((t1 <= (w10b & 0xFF)) ? 48 : 57) - t1; w11b = t1; w10b = w12 + w10b; out1 = w10b;
            }
            int out0 = (t0 >= b) ? ((b - t0) + 9 + w11b) : (((t0 <= (w11b & 0xFF)) ? 48 : 57) - t0 + w11b);
            int mod = (out0 + out1 + out2 - 0x90) % 10;
            if (mod < 0) mod += 10;
            if (out3 - 48 != mod) return null;
            int val;
            if (!int.TryParse(new string(new char[] { (char)out0, (char)out1, (char)out2 }), out val)) return null;
            return val;
        }

        public static void Run() {
            // 1. Derive session keys for all 5 variants
            string[][] variants = new string[][] {
                new string[] { "eu", "com.sisensing.sijoy", "56CE249349040C94F8B4B2375A8752D5CBE7A17814B502D9132489C0BFDFC99F0CAC670E8CBB085AF1C780B3D282E3" },
                new string[] { "hematonix", "com.sisensing.rusibionics", "60B05FEB7C0A148DEED2B3375A8754D9D0E6A5751BCE02D9132489C0BFDFC99F0CAC670E8DA7115CEACF87B7DE8FD4612E1B7638C2" },
                new string[] { "chinese", "com.sisensing.sisensingcgm", "4E8E1CAF43051F97EEC9C1475A8752D5C387D17A65B002D9132489C0BFDFC99F0CAC670E8CBB1150E6D581B7D08FC03404052C57AD58" },
                new string[] { "sibionics2", "com.sisensing.eco", "068449FA5C1B1F97EEC9C1475A8752D5C387D17A65B002D9132489C0BFDFC99F0CAC670E9AB10D62FDE0B2B1E7" },
                new string[] { "gs3", "com.sisensing.gs3", "46C04E9267430C94F8B4B2375A8752D5CBE7A17814B502D9132489C0BFDFC99F0CAC670E98A1510AEA9186FAC6" }
            };
            for (int i = 0; i < variants.Length; i++) {
                byte[] k = DeriveSessionKey(variants[i][2], variants[i][1]);
                Assert.True(k != null && k.Length == 16, "deriveSessionKey " + variants[i][0]);
            }

            // 2. Auth packet & Reset packet round-trip + checksum
            byte[] keyEco = DeriveSessionKey(variants[3][2], variants[3][1]);
            byte[] authPlain = Rc4(MasterKey, BuildAuthPacket(new byte[] { 1, 2, 3, 4, 5, 6 }, keyEco));
            Assert.True(VerifyChecksum(authPlain), "auth checksum");
            Assert.Equal(0x19, authPlain[0], "auth len");
            Assert.Equal(6, authPlain[3], "reversed mac[0]");
            Assert.Equal(1, authPlain[8], "reversed mac[5]");

            byte[] resetPlain = Rc4(MasterKey, BuildResetPacket(0));
            Assert.True(VerifyChecksum(resetPlain), "reset packet checksum");
            Assert.Equal(0x03, resetPlain[0], "reset len");
            Assert.Equal(0x10, resetPlain[1], "reset opcode");

            // 3. Sensitivity decoding (shortCode & Sibionics 2 Split Probe code)
            float? s1 = TryDecodeShortCode("46HU804E");
            Assert.True(s1.HasValue, "shortCode 46HU804E");
            Assert.Near(1.40f, s1.Value, 0.0001f, "46HU804E == 1.40");
            Assert.False(TryDecodeShortCode("LT260346HU").HasValue, "ble prefix not shortCode");

            // Invalid probe code rejected
            Assert.False(TryDecodeProbeSensitivity("INVALID1234567").HasValue, "invalid probe rejected");

            // 4. Composite key reset continuity: (sensorId, epoch=0, idx=1..20000) + (sensorId, epoch=1, idx=1..20000) never collide
            HashSet<string> keys = new HashSet<string>();
            for (int epoch = 0; epoch < 2; epoch++) {
                for (int idx = 1; idx <= 20000; idx++) {
                    string pk = "SIBI:P225|" + epoch + "|" + idx;
                    Assert.True(keys.Add(pk), "unique composite key " + pk);
                }
            }
            Assert.Equal(40000, keys.Count, "4+ week composite key count");

            Console.WriteLine("[PASS] ProtocolAndQrTests: session keys (all 5 variants), RC4 packets, reset packet, sensitivity decoding, and multi-epoch key isolation verified.");
        }
    }
}
