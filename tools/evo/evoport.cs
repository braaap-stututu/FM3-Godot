// Headless ForzaStudio EVO: port one FM4 car to FM3 (CarPortToFm3), then build an FM3 DLC package folder (DlcPackage.BuildFolderFm3).
// evoport.exe port <fm4 root> <fm3 root> <trial out> <MediaName> [donor]
// evoport.exe pack <fm3 root> <trial> <content out> <installed content> <offer|free> <name>
using System; using System.IO; using System.Text; using ForzaStudio;
class P {
  static int Main(string[] a) {
    try {
      if (a[0] == "port") {
        System.Collections.Generic.Dictionary<string, object> fixes = null;
        for (int pass = 0; pass < 2; pass++) {
          if (pass == 1 && Directory.Exists(a[3])) Directory.Delete(a[3], true);
          var p = new CarPortToFm3();
          p.SourceRoot = a[1]; p.TargetRoot = a[2]; p.OutputRoot = a[3]; p.MediaName = a[4];
          if (a.Length > 5) p.DonorMediaName = a[5];
          p.UpgradeChoicesHere = true;
          p.Fixes = fixes;
          Exception err = null;
          try { p.Run(); } catch (Exception e) { err = e; }
          Console.WriteLine("=== pass " + pass); Console.WriteLine(p.Report.ToString());
          var next = new System.Collections.Generic.Dictionary<string, object>();
          foreach (var i in p.Issues) {
            Console.WriteLine("ISSUE " + i.Kind + " " + i.Key + " (" + i.Where + "): " + i.Problem + " -> suggested " + i.Suggested);
            object pick = i.Suggested;
            foreach (var c in i.Choices) { Console.WriteLine("    choice " + c.Value + " = " + c.Label + (c.Recommended ? " (recommended)" : "")); if (pick == null && c.Recommended) pick = c.Value; }
            if (pick == null && i.Choices.Count > 0) pick = i.Choices[0].Value;
            if (pick != null && i.Key != null) { next[i.Key] = pick; Console.WriteLine("    -> " + pick); }
          }
          if (err != null) { Console.WriteLine("FAILED: " + err); return 2; }
          if (pass == 0 && next.Count == 0) return 0;
          if (pass == 0) { fixes = next; Console.WriteLine("rerunning with " + next.Count + " suggested fixes"); }
        }
        return 0;
      }
      if (a[0] == "pack") {
        var sb = new StringBuilder();
        int offer = a[5] == "free" ? DlcPackage.FreeOfferFm3(a[1], a[4]) : int.Parse(a[5]);
        Console.WriteLine("OFFER " + offer);
        string r = DlcPackage.BuildFolderFm3(a[1], a[2], a[3], a[4], offer, a[6], sb);
        Console.WriteLine(sb.ToString()); Console.WriteLine("PACKAGE " + r); return 0;
      }
    } catch (Exception e) { Console.WriteLine("FAILED: " + e); return 2; }
    return 1;
  }
}
