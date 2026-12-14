using System.Text;
using System.Text.Json;
using Microsoft.Win32;

namespace Diskmap;

internal static class ReviewDialog
{
    internal static IEnumerable<App> Installed()
    {
        foreach (var hive in new[] { Registry.CurrentUser, Registry.LocalMachine })
            foreach (var branch in new[] { @"SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall", @"SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall" })
            {
                using var key = hive.OpenSubKey(branch);
                if (key == null) continue;
                foreach (var name in key.GetSubKeyNames())
                {
                    using var item = key.OpenSubKey(name);
                    if (item?.GetValue("DisplayName") is string title && title.Length > 0)
                        yield return new(title, name);
                }
            }
    }

    internal static void Export(Form owner, byte[] data)
    {
        using var form = new Form { Text = "AI review · inspect paths before sharing", Width = 800, Height = 600, StartPosition = FormStartPosition.CenterParent };
        using var doc = JsonDocument.Parse(data);
        var preview = new TextBox
        {
            Multiline = true,
            ReadOnly = true,
            Dock = DockStyle.Fill,
            ScrollBars = ScrollBars.Vertical,
            Text = JsonSerializer.Serialize(doc.RootElement, new JsonSerializerOptions { WriteIndented = true }).ReplaceLineEndings()
        };
        var bar = new FlowLayoutPanel { Dock = DockStyle.Bottom, Height = 48 };
        var save = new Button { Text = "Save JSON…", AutoSize = true };
        var toggle = new Button { Text = "Share via MCP", AutoSize = true };
        var config = new TextBox { Dock = DockStyle.Bottom, ReadOnly = true, Multiline = true, Height = 80, Visible = false };
        bar.Controls.AddRange([save, toggle]);
        form.Controls.AddRange([preview, config, bar]);
        Share? share = null;
        save.Click += (_, _) =>
        {
            using var picker = new SaveFileDialog { Filter = "JSON|*.json", FileName = "diskmap-review.json" };
            if (picker.ShowDialog(form) == DialogResult.OK)
                try { File.WriteAllBytes(picker.FileName, data); } catch (Exception e) { MessageBox.Show(form, e.Message); }
        };
        toggle.Click += (_, _) =>
        {
            if (share == null)
            {
                string helper = Path.Combine(AppContext.BaseDirectory, "helper", "Mcp.exe");
                if (!File.Exists(helper)) { MessageBox.Show(form, "Use the packaged build to start the MCP helper."); return; }
                share = new Share(data);
                config.Text = "Keep this token private. Clients may retain copies. Closing this window revokes access.\r\n" +
                    JsonSerializer.Serialize(new { command = helper, args = new[] { share.Token } });
            }
            else { share.Dispose(); share = null; config.Clear(); }
            config.Visible = share != null;
            toggle.Text = share == null ? "Share via MCP" : "Stop sharing";
        };
        try { form.ShowDialog(owner); } finally { share?.Dispose(); }
    }

    internal static Finding[] Select(Form owner, List<Finding> findings)
    {
        using var form = new Form { Text = "Review storage · only developer files can be recycled", Width = 1000, Height = 570, StartPosition = FormStartPosition.CenterParent };
        var list = new ListView { Dock = DockStyle.Fill, View = View.Details, FullRowSelect = true, CheckBoxes = true, ShowItemToolTips = true };
        list.Columns.Add("Category", 155); list.Columns.Add("Size", 95); list.Columns.Add("Full path", 380); list.Columns.Add("Reason / Git status", 570);
        foreach (var f in findings)
        {
            var row = new ListViewItem([f.Kind, MainWindow.SizeText(f.Item.Bytes), f.Item.Path, f.Detail]) { Tag = f, ToolTipText = f.Detail };
            if (!f.CanRecycle) row.ForeColor = SystemColors.GrayText;
            list.Items.Add(row);
        }
        list.ItemCheck += (_, e) => { if (list.Items[e.Index].Tag is not Finding { CanRecycle: true }) e.NewValue = CheckState.Unchecked; };
        var button = new Button { Dock = DockStyle.Bottom, Text = "Review selection…", Height = 44 };
        Finding[] selected = [];
        button.Click += (_, _) =>
        {
            var picks = list.CheckedItems.Cast<ListViewItem>().Select(row => (Finding)row.Tag!).Where(f => f.CanRecycle).ToArray();
            if (picks.Length == 0) return;
            using var confirm = new Form { Text = "Review every selected folder and its contents", Width = 760, Height = 440, StartPosition = FormStartPosition.CenterParent };
            var paths = new TextBox
            {
                Dock = DockStyle.Fill,
                Multiline = true,
                ReadOnly = true,
                ScrollBars = ScrollBars.Vertical,
                Text = string.Join("\r\n\r\n", picks.Select(f => f.Item.Path + " · " + MainWindow.SizeText(f.Item.Bytes)))
            };
            var move = new Button { Text = $"Move {picks.Length} folders ({MainWindow.SizeText(picks.Sum(f => f.Item.Bytes))}) to Recycle Bin", Height = 46, Dock = DockStyle.Bottom, DialogResult = DialogResult.OK };
            confirm.Controls.AddRange([paths, move]);
            if (confirm.ShowDialog(form) == DialogResult.OK) { selected = picks; form.Close(); }
        };
        form.Controls.AddRange([list, button]);
        form.ShowDialog(owner);
        return selected;
    }
}
