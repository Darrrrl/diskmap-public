namespace Diskmap;

internal static class Program
{
    [STAThread]
    static void Main(string[] args)
    {
        ApplicationConfiguration.Initialize();
        var window = new MainWindow();
        if (args.Length == 1) window.Shown += (_, _) => window.Start(args[0]);
        Application.Run(window);
    }
}

sealed class CanvasPanel : Panel
{
    public CanvasPanel() { DoubleBuffered = true; ResizeRedraw = true; }
}

internal sealed class MainWindow : Form
{
    readonly string home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
    readonly FlowLayoutPanel bar = new() { Dock = DockStyle.Top, Height = 46, Padding = new Padding(5) };
    readonly FlowLayoutPanel crumbs = new() { Dock = DockStyle.Top, Height = 48, AutoScroll = true, WrapContents = false };
    readonly Label status = new() { Dock = DockStyle.Bottom, Height = 46, TextAlign = ContentAlignment.MiddleLeft, AutoEllipsis = true };
    readonly CanvasPanel map = new() { Dock = DockStyle.Fill, BackColor = Color.FromArgb(22, 31, 43) };
    readonly ListView list = new() { Dock = DockStyle.Left, Width = 320, View = View.Details, FullRowSelect = true, ShowItemToolTips = true };
    readonly TextBox search = new() { PlaceholderText = "Search names", Width = 140 };
    readonly ComboBox type = new() { DropDownStyle = ComboBoxStyle.DropDownList, Width = 86 };
    readonly ComboBox size = new() { DropDownStyle = ComboBoxStyle.DropDownList, Width = 95 };
    readonly ComboBox age = new() { DropDownStyle = ComboBoxStyle.DropDownList, Width = 100 };
    readonly Button cancel = new() { Text = "Cancel", Enabled = false, AutoSize = true };
    readonly Stack<List<Recycle.Receipt>> history = new();
    CancellationTokenSource? work, filter;
    Entry? root, folder;
    Scan? scan;
    Tile[] tiles = [];
    readonly Color[] colors = [Color.FromArgb(36, 102, 134), Color.FromArgb(59, 93, 163), Color.FromArgb(50, 124, 111), Color.FromArgb(118, 84, 156), Color.FromArgb(159, 79, 64)];
    public static string SizeText(long n) => n >= 1L << 30 ? $"{n / 1073741824d:N1} GiB" : n >= 1 << 20 ? $"{n / 1048576d:N1} MiB" : n >= 1024 ? $"{n / 1024d:N1} KiB" : $"{n} B";

    public MainWindow()
    {
        Text = "Diskmap · Windows preview"; Width = 1280; Height = 800; MinimumSize = new Size(960, 600);
        bar.AutoScroll = true; bar.WrapContents = false; bar.Height = 60;
        Controls.AddRange([map, list, crumbs, bar, status]);
        void Command(string name, Action action)
        {
            var button = new Button { Text = name, AutoSize = true };
            button.Click += (_, _) => action(); bar.Controls.Add(button);
        }
        Command("Choose folder", () =>
        {
            using var dialog = new FolderBrowserDialog { ShowNewFolderButton = false };
            if (dialog.ShowDialog(this) == DialogResult.OK) Start(dialog.SelectedPath);
        });
        Command("Rescan", () => { if (root != null) Start(root.Path); });
        Command("Review", () => Analyze(false));
        Command("Undo", Undo);
        Command("AI review", () => Analyze(true));
        Command("Skipped", () => { if (scan != null) MessageBox.Show(this, string.Join(Environment.NewLine, scan.Issues.Take(15)), scan.Skipped + " skipped · first 15"); });
        type.Items.AddRange(["Files", "Folders", "Both"]);
        size.Items.AddRange(["Any size", "≥ 10 MiB", "≥ 100 MiB", "≥ 1 GiB"]);
        age.Items.AddRange(["Any age", "≥ 30 days", "≥ 90 days", "≥ 365 days"]);
        type.SelectedIndex = size.SelectedIndex = age.SelectedIndex = 0;
        bar.Controls.AddRange([search, type, size, age, cancel]);
        cancel.Click += (_, _) => work?.Cancel();
        search.TextChanged += (_, _) => Filter();
        foreach (var c in new[] { type, size, age }) c.SelectedIndexChanged += (_, _) => Filter();
        list.Columns.Add("Largest items", 206); list.Columns.Add("On disk", 92);
        list.ItemSelectionChanged += (_, e) => { if (e.IsSelected && e.Item?.Tag is Entry n) Describe(n); };
        list.DoubleClick += (_, _) => { if (list.SelectedItems.Count > 0 && list.SelectedItems[0].Tag is Entry n) Open(n); };
        map.Paint += Draw;
        map.MouseMove += (_, e) => { if (Hit(e.Location) is Entry n) Describe(n); };
        map.MouseClick += (_, e) => { if (Hit(e.Location) is Entry n) Open(n); };
        FormClosing += (_, _) => { work?.Cancel(); filter?.Cancel(); };
        status.Text = "Choose a local folder or drive. Links and cloud placeholders are skipped.";
    }

    // For the smoke test.
    internal Tile[] Drawn => tiles;
    internal ListView.ListViewItemCollection Results => list.Items;
    internal string Status => status.Text;
    internal void Search(string text) => search.Text = text;
    internal bool Working => work != null;
    internal void Stop() => work?.Cancel();
    internal void ClickAt(Point point) { if (Hit(point) is Entry n) Open(n); }

    Entry? Hit(Point point) => tiles.FirstOrDefault(t => t.Bounds.Contains(point)).Entry;
    void Describe(Entry n)
    {
        if (work == null) status.Text = $"{n.Path}    {SizeText(n.Bytes)} on disk · {SizeText(n.Logical)} logical · {n.Modified.ToLocalTime():g} · {scan?.Skipped} skipped";
    }
    void Draw(object? sender, PaintEventArgs e)
    {
        if (folder == null || folder.Bytes == 0)
        {
            tiles = [];
            TextRenderer.DrawText(e.Graphics, folder == null ? "Choose a folder to map your storage" : "No allocated data in this folder", Font, map.ClientRectangle, Color.White, TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter);
            return;
        }
        tiles = Tiles.Layout(folder, map.ClientRectangle).ToArray();
        int i = 0;
        foreach (var t in tiles)
        {
            var rect = Rectangle.Round(t.Bounds);
            rect.Inflate(-1, -1);
            if (rect.Width <= 0 || rect.Height <= 0) continue;
            using var brush = new SolidBrush(colors[i++ % colors.Length]);
            e.Graphics.FillRectangle(brush, rect);
            if (rect.Width < 44 || rect.Height < 22) continue;
            rect.Inflate(-5, -3);
            TextRenderer.DrawText(e.Graphics, t.Entry.Name + (rect.Height >= 42 ? "\n" + SizeText(t.Entry.Bytes) : ""), Font, rect, Color.White,
                TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix | TextFormatFlags.WordBreak);
        }
    }

    internal void Open(Entry n)
    {
        Describe(n);
        if (!n.Directory) return;
        folder = n;
        crumbs.Controls.Clear();
        var chain = new Stack<Entry>();
        for (var p = n; p != null; p = p.Parent) chain.Push(p);
        foreach (var p in chain)
        {
            var b = new Button { Text = p.Name, AutoSize = true, FlatStyle = FlatStyle.Flat, UseMnemonic = false };
            b.Click += (_, _) => Open(p); crumbs.Controls.Add(b);
        }
        map.Invalidate(); Filter();
    }

    async void Filter()
    {
        filter?.Cancel();
        if (folder == null) return;
        filter = new();
        var token = filter.Token;
        var current = folder; var query = search.Text.Trim(); int mode = type.SelectedIndex;
        long min = new long[] { 0, 10 << 20, 100 << 20, 1 << 30 }[size.SelectedIndex];
        // "Any age" must not filter, or future-dated files and their folders vanish.
        var cutoff = age.SelectedIndex == 0 ? DateTime.MaxValue : DateTime.UtcNow.AddDays(-new[] { 0, 30, 90, 365 }[age.SelectedIndex]);
        try
        {
            await Task.Delay(150, token);
            var results = await Task.Run(() => current.Walk().Skip(1).Where(n =>
            {
                token.ThrowIfCancellationRequested();
                return (mode == 2 || n.Directory == (mode == 1)) && n.Bytes >= min && n.Modified <= cutoff &&
                    n.Name.Contains(query, StringComparison.OrdinalIgnoreCase);
            }).OrderByDescending(n => n.Bytes).Take(500).ToArray(), token);
            if (token.IsCancellationRequested || IsDisposed) return;
            list.BeginUpdate(); list.Items.Clear();
            foreach (var n in results) list.Items.Add(new ListViewItem([n.Name, SizeText(n.Bytes)]) { Tag = n, ToolTipText = n.Path });
            list.EndUpdate();
        }
        catch (OperationCanceledException) { }
    }

    void Busy(bool busy)
    {
        foreach (Control c in bar.Controls) c.Enabled = !busy;
        cancel.Enabled = busy;
        if (!busy) { work?.Dispose(); work = null; }
    }
    internal async void Start(string path)
    {
        if (work != null) return;
        work = new(); Busy(true); status.Text = "Scanning " + path;
        var progress = new Progress<int>(count => { if (work != null) status.Text = $"Scanning · {count:N0} files"; });
        var next = new Scan();
        try
        {
            var token = work.Token;
            var tree = await Task.Run(() => next.Run(path, token, ((IProgress<int>)progress).Report), token);
            token.ThrowIfCancellationRequested();
            scan = next; root = tree; Busy(false); Open(tree);
        }
        catch (OperationCanceledException) { status.Text = "Scan cancelled."; }
        catch (Exception ex) { status.Text = ex.Message; }
        finally { Busy(false); }
    }

    async void Analyze(bool export)
    {
        if (root == null || scan == null || work != null) return;
        work = new(); Busy(true); status.Text = "Checking project and app metadata…";
        try
        {
            var token = work.Token;
            var found = await Task.Run(() => Review.Find(root, home, ReviewDialog.Installed(), DateTime.UtcNow, token), token);
            token.ThrowIfCancellationRequested();
            if (export)
            {
                var drive = new DriveInfo(Path.GetPathRoot(root.Path)!);
                var data = await Task.Run(() => Review.Export(root, home, found, scan.Skipped, drive.TotalSize, drive.AvailableFreeSpace), token);
                token.ThrowIfCancellationRequested();
                ReviewDialog.Export(this, data);
            }
            else
            {
                if (found.Count == 0) { MessageBox.Show(this, "No matching files or old projects."); return; }
                var choices = ReviewDialog.Select(this, found);
                var receipts = new List<Recycle.Receipt>();
                foreach (var f in choices)
                    try { receipts.Add(Recycle.Move(f, home)); }
                    catch (Exception ex) { MessageBox.Show(this, f.Item.Path + "\n" + ex.Message, "Could not recycle"); }
                if (receipts.Count > 0) { history.Push(receipts); BeginInvoke(() => Start(root.Path)); }
            }
        }
        catch (OperationCanceledException) { }
        catch (Exception ex) { MessageBox.Show(this, ex.Message); }
        finally { Busy(false); Describe(root); }
    }

    void Undo()
    {
        if (!history.TryPop(out var batch)) { MessageBox.Show(this, "No moves to undo in this session."); return; }
        var failed = new List<Recycle.Receipt>();
        foreach (var receipt in batch)
            try { Recycle.Undo(receipt, home); }
            catch (Exception ex) { failed.Add(receipt); MessageBox.Show(this, ex.Message, "Undo needs attention"); }
        if (failed.Count > 0) history.Push(failed);
        if (root != null) Start(root.Path);
    }
}
