using System.Text.Json;

namespace Derminal.Host.Tests;

public sealed class DiscoveryTests
{
    [Fact]
    public void DeletedProjectDoesNotAbortDiscovery()
    {
        var root = Directory.CreateTempSubdirectory("derminal-discovery-");
        try
        {
            string removed = root.CreateSubdirectory("removed").FullName;
            string kept = root.CreateSubdirectory("kept").FullName;
            string file = Path.Combine(kept, "conversation.jsonl");
            File.WriteAllText(file, string.Empty);
            string[] projects = ClaudeDiscovery.Entries(root.FullName).ToArray();
            Directory.Delete(removed);
            Assert.Equal(file, Assert.Single(projects.SelectMany(static dir => ClaudeDiscovery.Entries(dir, "*.jsonl"))));
        }
        finally
        {
            root.Delete(recursive: true);
        }
    }

    [Fact]
    public void DiscoverySortsAllConversationsBeforeTakingRecentOnes()
    {
        var home = Directory.CreateTempSubdirectory("derminal-discovery-");
        try
        {
            string project = home.CreateSubdirectory("projects/test").FullName;
            for (int i = 0; i < 4098; ++i)
            {
                File.WriteAllText(Path.Combine(project, $"{Guid.NewGuid():D}.jsonl"), string.Empty);
            }

            // Make the last file in actual enumeration order the newest conversation.
            string newest = Directory.EnumerateFiles(project, "*.jsonl").Last();
            File.WriteAllText(newest, JsonSerializer.Serialize(new { type = "user", cwd = project, message = new { content = "recent" } }));
            File.SetLastWriteTimeUtc(newest, DateTime.UtcNow.AddMinutes(1));
            Assert.Equal("recent", Assert.Single(new ClaudeDiscovery(home.FullName).Discover([]).Resumable).Prompt);
        }
        finally
        {
            home.Delete(recursive: true);
        }
    }
}
