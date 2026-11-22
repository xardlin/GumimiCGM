using System;
using System.IO;

namespace ParityVerifier {
    internal static class Program {
        private static int Main(string[] args) {
            try {
                string exeDir = AppDomain.CurrentDomain.BaseDirectory;
                string root = Path.GetFullPath(Path.Combine(exeDir, "..", ".."));
                string fixtures = Path.Combine(root, "vendor", "jugglucong", "Common", "src", "test", "resources");
                if (!Directory.Exists(fixtures)) {
                    fixtures = Path.Combine(Directory.GetCurrentDirectory(), "vendor", "jugglucong", "Common", "src", "test", "resources");
                }
                if (!Directory.Exists(fixtures)) {
                    throw new DirectoryNotFoundException("Cannot locate fixtures directory: " + fixtures);
                }

                Console.WriteLine("Running GumimiCGM Windows ParityVerifier against ctqvva/JugglucoNG fixtures...");
                V116AParityTests.Run(fixtures);
                V115GParityTests.Run(fixtures);
                ProtocolAndQrTests.Run();
                PredictionAndAlarmTests.Run();
                V2ModulesTests.Run();
                V3ModulesTests.Run(fixtures);
                Console.WriteLine("ALL PARITY & PROTOCOL SUITES PASSED (0 failures).");
                return 0;
            } catch (Exception ex) {
                Console.Error.WriteLine("VERIFICATION FAILED: " + ex);
                return 1;
            }
        }
    }
}
