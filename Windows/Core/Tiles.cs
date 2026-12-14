using System.Drawing;
namespace Diskmap;

public record struct Tile(Entry Entry, RectangleF Bounds);
public static class Tiles
{
    public static IEnumerable<Tile> Layout(Entry folder, RectangleF bounds)
    {
        var items = folder.Children!;
        var result = new List<Tile>();
        void Split(int first, int end, long bytes, RectangleF rect)
        {
            if (bytes <= 0 || rect.Width < 1 || rect.Height < 1) return;
            if (end - first == 1) { result.Add(new(items[first], rect)); return; }
            long sum = items[first].Bytes;
            int mid = first + 1;
            while (mid < end - 1 && sum < bytes / 2) sum += items[mid++].Bytes;
            float fraction = (float)sum / bytes;
            var a = rect; var b = rect;
            if (rect.Width >= rect.Height) { a.Width *= fraction; b.X += a.Width; b.Width -= a.Width; }
            else { a.Height *= fraction; b.Y += a.Height; b.Height -= a.Height; }
            Split(first, mid, sum, a);
            Split(mid, end, bytes - sum, b);
        }
        Split(0, items.Count, folder.Bytes, bounds);
        return result;
    }
}
