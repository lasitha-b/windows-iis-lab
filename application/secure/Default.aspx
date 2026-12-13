<%@ Page Language="C#" %>
<script runat="server">
    // Served only after IIS Windows Authentication (anonymous is disabled for /secure).
    protected string H(string s) { return Server.HtmlEncode(s); }
</script>
<!DOCTYPE html>
<html>
<head><meta charset="utf-8" /><title>WinLab - Windows Authentication</title>
<style>body { font-family: Segoe UI, Arial, sans-serif; margin: 2em; } td { padding: 4px 12px; border: 1px solid #ccc; }</style>
</head>
<body>
    <h1>Windows Authentication</h1>
    <table>
        <tr><td>IsAuthenticated: <%= User.Identity.IsAuthenticated %></td></tr>
        <tr><td>User: <%= H(User.Identity.Name) %></td></tr>
        <tr><td>Authentication type: <%= H(User.Identity.AuthenticationType) %></td></tr>
        <tr><td>Server: <%= H(Environment.MachineName) %></td></tr>
    </table>
    <p><a href="../">back</a></p>
</body>
</html>
