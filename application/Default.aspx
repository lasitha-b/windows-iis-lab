<%@ Page Language="C#" %>
<%@ Import Namespace="System.IO" %>
<%@ Import Namespace="Microsoft.Win32" %>
<script runat="server">
    // WinLab sample application: shows what the server is running.
    protected string Reg(string path, string name)
    {
        using (RegistryKey k = Registry.LocalMachine.OpenSubKey(path))
        {
            object v = (k == null) ? null : k.GetValue(name);
            return v == null ? "" : v.ToString();
        }
    }

    protected string LabRole()
    {
        string f = Server.MapPath("~/App_Data/lab-role.txt");
        return File.Exists(f) ? File.ReadAllText(f).Trim() : "unknown";
    }

    protected string OsBuild()
    {
        const string cv = @"SOFTWARE\Microsoft\Windows NT\CurrentVersion";
        return Reg(cv, "CurrentBuildNumber") + "." + Reg(cv, "UBR");
    }

    protected string H(string s) { return Server.HtmlEncode(s); }
</script>
<!DOCTYPE html>
<html>
<head>
    <meta charset="utf-8" />
    <title>WinLab - <%= H(Environment.MachineName) %></title>
    <style>
        body { font-family: Segoe UI, Arial, sans-serif; margin: 2em; color: #1f2328; }
        table { border-collapse: collapse; }
        td { border: 1px solid #d0d7de; padding: 6px 12px; }
        td:first-child { font-weight: 600; background: #f6f8fa; }
        .role { display: inline-block; padding: 2px 10px; border-radius: 10px; background: #ddf4ff; }
    </style>
</head>
<body>
    <h1>WinLab IIS sample application</h1>
    <p>Lab role: <span class="role"><%= H(LabRole()) %></span></p>
    <table>
        <tr><td>Server</td><td><%= H(Environment.MachineName) %></td></tr>
        <tr><td>Operating system</td><td><%= H(Reg(@"SOFTWARE\Microsoft\Windows NT\CurrentVersion", "ProductName")) %></td></tr>
        <tr><td>OS build</td><td><%= H(OsBuild()) %></td></tr>
        <tr><td>Web server</td><td><%= H(Request.ServerVariables["SERVER_SOFTWARE"]) %></td></tr>
        <tr><td>CLR version</td><td><%= H(Environment.Version.ToString()) %></td></tr>
        <tr><td>.NET Framework release</td><td><%= H(Reg(@"SOFTWARE\Microsoft\NET Framework Setup\NDP\v4\Full", "Release")) %></td></tr>
        <tr><td>Application pool identity</td><td><%= H(System.Security.Principal.WindowsIdentity.GetCurrent().Name) %></td></tr>
        <tr><td>Pipeline mode</td><td><%= HttpRuntime.UsingIntegratedPipeline ? "Integrated" : "Classic" %></td></tr>
        <tr><td>Server time (UTC)</td><td><%= DateTime.UtcNow.ToString("u") %></td></tr>
    </table>
    <p><a href="secure/">Windows Authentication test (/secure/)</a> &middot; <a href="health.aspx">health</a></p>
</body>
</html>
