using System;
using System.Drawing;

namespace Psmd.Core
{
    /// <summary>
    /// High-speed GDI+ oscilloscope, VU meter, and XY phase scope renderer
    /// using reusable preallocated PointF arrays (avoids PowerShell loop overhead).
    /// </summary>
    public class ScopeRenderer
    {
        private PointF[] _ptsBuffer = new PointF[2048];
        private PointF[] _xyBuffer = new PointF[512];

        public static int FindZeroCrossTrigger(float[] samples, int windowLen)
        {
            if (samples == null) return 0;
            int maxSearch = samples.Length - windowLen - 1;
            if (maxSearch <= 1) return 0;
            for (int i = 1; i < maxSearch; i++)
            {
                if (samples[i - 1] <= 0.0f && samples[i] > 0.0f)
                    return i;
            }
            return 0;
        }

        public static void DrawGridAndCenter(Graphics g, int x0, int y0, int w, int h, Pen gridPen, Pen centerPen)
        {
            int midY = y0 + (h / 2);
            g.DrawLine(gridPen, x0, y0 + (h / 4), x0 + w, y0 + (h / 4));
            g.DrawLine(gridPen, x0, y0 + (3 * h / 4), x0 + w, y0 + (3 * h / 4));
            int stepX = Math.Max(24, w / 8);
            for (int x = stepX; x < w; x += stepX)
            {
                g.DrawLine(gridPen, x0 + x, y0, x0 + x, y0 + h);
            }
            g.DrawLine(centerPen, x0, midY, x0 + w, midY);
        }

        public void DrawWaveTrace(Graphics g, float[] samples, int startIdx, int count, int x0, int y0, int w, int h, double gain, Pen pen)
        {
            if (samples == null || count < 2 || w < 4) return;
            if (startIdx < 0) startIdx = 0;
            if (startIdx + count > samples.Length) count = samples.Length - startIdx;
            if (count < 2) return;

            if (_ptsBuffer.Length != count)
            {
                _ptsBuffer = new PointF[count];
            }

            double midY = y0 + (h * 0.5);
            double halfH = h * 0.44;
            double dx = (double)w / (count - 1);

            for (int i = 0; i < count; i++)
            {
                double s = samples[startIdx + i] * gain;
                if (s > 1.0) s = 1.0;
                else if (s < -1.0) s = -1.0;
                _ptsBuffer[i] = new PointF((float)(x0 + i * dx), (float)(midY - s * halfH));
            }
            g.DrawLines(pen, _ptsBuffer);
        }

        public void DrawXyPhaseScope(Graphics g, float[] left, float[] right, int x0, int y0, int w, int h, Pen gridPen, Pen xyPen)
        {
            if (left == null || right == null) return;
            double cx = x0 + (w * 0.5);
            double cy = y0 + (h * 0.5);
            g.DrawLine(gridPen, (int)cx, y0, (int)cx, y0 + h);
            g.DrawLine(gridPen, x0, (int)cy, x0 + w, (int)cy);

            int step = 4;
            int len = Math.Min(left.Length, right.Length);
            int count = len / step;
            if (count < 2) return;

            if (_xyBuffer.Length != count)
            {
                _xyBuffer = new PointF[count];
            }

            double rad = Math.Min(w, h) * 0.44;
            for (int i = 0; i < count; i++)
            {
                int idx = i * step;
                double lVal = left[idx];
                double rVal = right[idx];
                double gx = (rVal - lVal) * 0.707;
                double gy = (lVal + rVal) * 0.707;
                if (gx > 1.0) gx = 1.0; else if (gx < -1.0) gx = -1.0;
                if (gy > 1.0) gy = 1.0; else if (gy < -1.0) gy = -1.0;
                _xyBuffer[i] = new PointF((float)(cx + gx * rad), (float)(cy - gy * rad));
            }
            g.DrawLines(xyPen, _xyBuffer);
        }

        public static void DrawVuBar(Graphics g, int x, int y, int w, int h, double level, Brush bgBrush, Brush greenBrush, Brush yellowBrush, Brush redBrush)
        {
            g.FillRectangle(bgBrush, x, y, w, h);
            if (level <= 0.002) return;
            if (level > 1.0) level = 1.0;
            const int segs = 14;
            int lit = (int)Math.Ceiling(level * segs);
            int segH = Math.Max(2, (h - (segs - 1)) / segs);
            for (int s = 0; s < lit; s++)
            {
                int sy = y + h - ((s + 1) * (segH + 1)) + 1;
                if (sy < y) break;
                Brush b = (s >= 11) ? redBrush : (s >= 8) ? yellowBrush : greenBrush;
                g.FillRectangle(b, x + 1, sy, w - 2, segH);
            }
        }
    }
}
