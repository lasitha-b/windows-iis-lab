<%@ Page Language="C#" %>
<script runat="server">
    // Plain-text health endpoint used by the WinLab verification checks.
    protected void Page_Load(object sender, EventArgs e)
    {
        Response.ContentType = "text/plain";
        Response.Cache.SetCacheability(HttpCacheability.NoCache);
        Response.Write("status=OK\n");
        Response.Write("server=" + Environment.MachineName + "\n");
        Response.Write("clr=" + Environment.Version + "\n");
        Response.Write("utc=" + DateTime.UtcNow.ToString("o") + "\n");
        Response.End();
    }
</script>
