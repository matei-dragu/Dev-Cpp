using System;
using System.Collections.Generic;
using System.Collections.Specialized;
using System.IO;
using System.Security.Cryptography;
using System.Threading;
using System.Threading.Tasks;

namespace DevCpp.Build
{
    // Loaded in memory by PowerShell. Paths always come from the filesystem,
    // never from the manifest being checked.
    public static class PayloadInventory
    {
        public static List<string> GetPaths(string root)
        {
            var directory = new DirectoryInfo(root);
            if ((directory.Attributes & FileAttributes.ReparsePoint) != 0)
                throw new IOException("Link in compiler payload: " + root);

            // Check each directory before descending, including empty directories.
            var pending = new Stack<DirectoryInfo>();
            var paths = new List<string>();
            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            int prefix = directory.FullName.Length;
            if (!Path.EndsInDirectorySeparator(directory.FullName)) prefix++;
            pending.Push(directory);
            while (pending.Count > 0)
            {
                foreach (var entry in pending.Pop().EnumerateFileSystemInfos())
                {
                    if ((entry.Attributes & FileAttributes.ReparsePoint) != 0)
                        throw new IOException("Link in compiler payload: " + entry.FullName);
                    string relative = entry.FullName.Substring(prefix).Replace('\\', '/');
                    if (!seen.Add(relative))
                        throw new IOException("Conflicting Windows payload path '" + relative + "'.");
                    if (entry is DirectoryInfo child)
                        pending.Push(child);
                    else
                        paths.Add(relative);
                }
            }
            paths.Sort(StringComparer.Ordinal);
            return paths;
        }

        public static long HashRange(string root, List<string> paths, object[] files,
                                     int first, int end, int workers)
        {
            long total = 0;
            var options = new ParallelOptions { MaxDegreeOfParallelism = workers };
            // Each worker owns its hash instance. Write into the sorted slot so
            // scheduling never changes the manifest or repair index.
            Parallel.For(first, end, options, SHA256.Create, (i, state, sha) =>
            {
                string path = paths[i];
                using var stream = File.OpenRead(Path.Combine(root, path));
                string hash = BitConverter.ToString(sha.ComputeHash(stream)).Replace("-", "").ToLowerInvariant();
                long size = stream.Length;
                files[i] = new OrderedDictionary(3, StringComparer.OrdinalIgnoreCase)
                {
                    { "path", path }, { "size", size }, { "sha256", hash }
                };
                Interlocked.Add(ref total, size);
                return sha;
            }, sha => sha.Dispose());
            return total;
        }
    }
}
