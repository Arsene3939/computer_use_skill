# 原神秘境導航用的影像偵測：
#   [GIVision]::Heading(png, ox, oy)  小地圖藍色箭頭 → 角色朝向（度，0=北、90=東、順時針）；-1 = 讀不到
#     ox,oy = 圖片左上角在 1920x1080 畫面內的座標（全螢幕圖為 0,0）
#   [GIVision]::TreeX(img)            面向古樹時，樹＋後方暖色大門的水平中心；回傳 {x, 強度, 寬度}（1920 座標），強度太低 = 沒找到
if (-not ('GIVision' -as [type])) {
  Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition @'
using System; using System.Collections.Generic; using System.Drawing; using System.Drawing.Imaging; using System.Runtime.InteropServices;
public static class GIVision {
  static byte[] Load(string p, out int W, out int H, out int S) {
    using (var b = new Bitmap(p)) { W = b.Width; H = b.Height;
      var d = b.LockBits(new Rectangle(0,0,W,H), ImageLockMode.ReadOnly, PixelFormat.Format24bppRgb);
      S = d.Stride; var a = new byte[S*H]; Marshal.Copy(d.Scan0, a, 0, a.Length); b.UnlockBits(d); return a; }
  }
  public static double Heading(string path, int ox, int oy) {
    int W,H,S; var a = Load(path, out W, out H, out S);
    int cx = 168-ox, cy = 125-oy, R = 22;
    var set = new HashSet<int>(); double sx=0, sy=0; int n=0;
    for (int y=Math.Max(0,cy-R); y<Math.Min(H,cy+R); y++) for (int x=Math.Max(0,cx-R); x<Math.Min(W,cx+R); x++) {
      int o=y*S+x*3; int b=a[o], g=a[o+1], r=a[o+2];
      if (b>205 && g>150 && r<110 && b-r>120) { set.Add(y*4096+x); sx+=x; sy+=y; n++; } }
    if (n<60) return -1; sx/=n; sy/=n;
    // 箭頭只有一條對稱軸：找鏡射重疊最多的軸，再用「前端較窄」決定方向
    double best=-1, ba=0;
    for (int t=0; t<180; t++) { double th=t*Math.PI/180, ux=Math.Sin(th), uy=-Math.Cos(th); double hit=0;
      foreach (int k in set) { double dx=(k%4096)-sx, dy=(k/4096)-sy; double p=dx*ux+dy*uy;
        double mx=2*p*ux-dx+sx, my=2*p*uy-dy+sy;
        int fx=(int)Math.Floor(mx), fy=(int)Math.Floor(my); double qx=mx-fx, qy=my-fy;
        if(set.Contains(fy*4096+fx)) hit+=(1-qx)*(1-qy); if(set.Contains(fy*4096+fx+1)) hit+=qx*(1-qy);
        if(set.Contains((fy+1)*4096+fx)) hit+=(1-qx)*qy; if(set.Contains((fy+1)*4096+fx+1)) hit+=qx*qy; }
      if (hit>best) { best=hit; ba=t; } }
    double a0=ba*Math.PI/180, vx=Math.Sin(a0), vy=-Math.Cos(a0), wf=0, wb=0; int nf=0, nb=0;
    foreach (int k in set) { double dx=(k%4096)-sx, dy=(k/4096)-sy; double p=dx*vx+dy*vy, q=Math.Abs(dx*vy-dy*vx);
      if (p>2) { wf+=q; nf++; } else if (p<-2) { wb+=q; nb++; } }
    if (nf>0 && nb>0 && wf/nf > wb/nb) ba+=180;
    return ba%360;
  }
  public static double[] TreeX(string path) {
    int W,H,S; var a = Load(path, out W, out H, out S); double k=W/1920.0;
    int x0=(int)(320*k), x1=(int)(1580*k), y0=(int)(60*k), y1=(int)(370*k); var c=new double[W];
    for (int x=x0;x<x1;x++) { int n=0,m=0; for (int y=y0;y<y1;y+=2) { int o=y*S+x*3; int b=a[o], g=a[o+1], r=a[o+2]; m++;
        if (r>b+18 && r>=g-4 && r>70) n++; } c[x]=(double)n/m; }
    int win=(int)(560*k); double sum=0,best=0; int bx=0;
    for (int x=x0;x<x1;x++) { sum+=c[x]; if (x-win>=x0) sum-=c[x-win]; if (sum>best){best=sum;bx=x;} }
    double wx=0,ws=0; for (int x=Math.Max(x0,bx-win);x<=bx;x++){wx+=x*c[x];ws+=c[x];}
    int width=0; for (int x=x0;x<x1;x++) if (c[x]>0.35) width++;
    return new double[]{ ws>0?wx/ws/k:0, best/win, width/k };
  }
}
'@
}
