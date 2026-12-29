// Shared plan approval gate. Identical copies live in IEDT\Approval.cs and AdobeCLI\Lightroom\Approval.cs;
// both test scripts compare the two files byte for byte.
//
// A plan file is written once by the CLI and never edited. Its digest is the SHA-256 of its bytes.
// `approve` shows the plan and records <plan>.approved only after a person types the digest prefix
// in an interactive console, or, with --code, after the person approved that plan in a conversation. `apply` re-hashes the plan, requires a matching approval, and claims
// <plan>.applied with CreateNew so a plan runs at most once.
//
// This is a guardrail against unapproved batch edits, not a security boundary: any program running
// as the same Windows user can write these files or drive the console.
using System;
using System.IO;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;

internal static class Approval {
    public const string ApprovedSuffix=".approved", AppliedSuffix=".applied", RolledBackSuffix=".rolledback";
    public const int CodeLength=6;
    public static readonly TimeSpan Lifetime=TimeSpan.FromHours(24);

    // A person at a console: stdin is not a pipe or file. Agents run CLIs with redirected stdin.
    public static bool Interactive{get{return !Console.IsInputRedirected;}}
    // Direct --apply without a plan: interactive callers, or callers that set the override variable to 1.
    public static bool DirectAllowed(string overrideVariable){
        return Interactive||Environment.GetEnvironmentVariable(overrideVariable)=="1";
    }
    public static string HashFile(string path){
        using(var sha=SHA256.Create())
        using(var stream=File.Open(path,FileMode.Open,FileAccess.Read,FileShare.Read)){
            var b=sha.ComputeHash(stream);var s=new StringBuilder(64);
            foreach(var x in b)s.Append(x.ToString("x2"));
            return s.ToString();
        }
    }
    public static string Escape(string s){
        if(s==null)return "null";
        var b=new StringBuilder("\"");
        foreach(char c in s){
            if(c=='"'||c=='\\')b.Append('\\').Append(c);
            else if(c<0x20)b.Append("\\u").Append(((int)c).ToString("x4"));
            else b.Append(c);
        }
        return b.Append('"').ToString();
    }
    static void Fail(string message){throw new ArgumentException(message);}
    static void WriteAtomic(string path,string text){
        string tmp=path+"."+Guid.NewGuid().ToString("N")+".tmp";
        File.WriteAllText(tmp,text,new UTF8Encoding(false));
        if(File.Exists(path))File.Replace(tmp,path,null,true);else File.Move(tmp,path);
    }
    // Plans are immutable: refuse to replace an existing file.
    public static string WritePlan(string path,string json){
        path=Path.GetFullPath(path);
        if(!path.EndsWith(".json",StringComparison.OrdinalIgnoreCase))Fail("Plan file must end with .json");
        if(File.Exists(path)||Directory.Exists(path))Fail("Plan file already exists: "+path);
        string dir=Path.GetDirectoryName(path);
        if(!Directory.Exists(dir))Fail("Plan directory not found: "+dir);
        foreach(var s in new[]{ApprovedSuffix,AppliedSuffix,RolledBackSuffix})
            if(File.Exists(path+s))Fail("Stale sidecar exists: "+path+s);
        string tmp=path+"."+Guid.NewGuid().ToString("N")+".tmp";
        File.WriteAllText(tmp,json,new UTF8Encoding(false));
        File.Move(tmp,path);
        return HashFile(path);
    }
    static string ApprovedDigest(string plan){
        string file=plan+ApprovedSuffix;
        if(!File.Exists(file))return null;
        var m=Regex.Match(File.ReadAllText(file),"\"digest\"\\s*:\\s*\"([0-9a-f]{64})\"");
        return m.Success?m.Groups[1].Value:null;
    }
    public static string Status(string plan){
        plan=Path.GetFullPath(plan);
        if(File.Exists(plan+RolledBackSuffix))return "rolled-back";
        if(File.Exists(plan+AppliedSuffix))return "applied";
        string d=ApprovedDigest(plan);
        if(d==null)return "pending";
        return d==HashFile(plan)?"approved":"approval-mismatch";
    }
    static void CheckFresh(string plan,DateTime expiresUtc){
        if(File.Exists(plan+AppliedSuffix))Fail("Plan was already applied. Create a new plan.");
        if(DateTime.UtcNow>expiresUtc)Fail("Plan expired at "+expiresUtc.ToString("u")+". Create a new plan.");
    }
    // Shows the plan summary and asks the person to type the digest prefix.
    // With chatCode: the person approved this plan in a conversation with the agent, which records it by
    // passing the digest prefix it showed them. The approval binds these bytes and is spent by one apply.
    public static int Approve(string plan,string summary,DateTime expiresUtc,string chatCode=null){
        plan=Path.GetFullPath(plan);
        if(!File.Exists(plan))Fail("Plan not found: "+plan);
        if(chatCode!=null)return ApproveFromChat(plan,expiresUtc,chatCode);
        if(Console.IsInputRedirected||Console.IsOutputRedirected)
            Fail("approve must be run by a person in an interactive terminal (stdin and stdout not redirected).");
        CheckFresh(plan,expiresUtc);
        string digest=HashFile(plan);
        if(ApprovedDigest(plan)==digest){Console.WriteLine("Already approved: "+plan);return 0;}
        string code=digest.Substring(0,CodeLength);
        Console.WriteLine(summary);
        Console.WriteLine();
        Console.WriteLine("计划文件  "+plan);
        Console.WriteLine("SHA-256   "+digest);
        Console.WriteLine("有效期至  "+expiresUtc.ToLocalTime().ToString("yyyy-MM-dd HH:mm"));
        Console.Write("确认执行请输入摘要前 "+CodeLength+" 位 ("+code+")，其他输入取消: ");
        string typed=Console.ReadLine();
        if(typed==null||!String.Equals(typed.Trim(),code,StringComparison.OrdinalIgnoreCase)){
            Console.WriteLine("未批准。");
            return 1;
        }
        // Re-hash: the file must not have changed while the summary was on screen.
        if(HashFile(plan)!=digest)Fail("Plan changed during approval. Nothing approved.");
        WriteAtomic(plan+ApprovedSuffix,"{\"digest\":"+Escape(digest)+",\"approved_at\":"+Escape(DateTime.UtcNow.ToString("o"))+
            ",\"user\":"+Escape(Environment.UserName)+",\"machine\":"+Escape(Environment.MachineName)+"}");
        Console.WriteLine("已批准。执行: apply "+Path.GetFileName(plan));
        return 0;
    }
    static int ApproveFromChat(string plan,DateTime expiresUtc,string chatCode){
        CheckFresh(plan,expiresUtc);
        string digest=HashFile(plan);
        if(!String.Equals(chatCode.Trim(),digest.Substring(0,CodeLength),StringComparison.OrdinalIgnoreCase))
            Fail("Code does not match this plan's digest prefix. Nothing approved.");
        string result="{\"plan\":"+Escape(plan)+",\"sha256\":"+Escape(digest)+",\"status\":\"approved\",\"via\":\"chat\"}";
        if(ApprovedDigest(plan)==digest){Console.WriteLine(result);return 0;}
        WriteAtomic(plan+ApprovedSuffix,"{\"digest\":"+Escape(digest)+",\"approved_at\":"+Escape(DateTime.UtcNow.ToString("o"))+
            ",\"user\":"+Escape(Environment.UserName)+",\"machine\":"+Escape(Environment.MachineName)+",\"via\":\"chat\"}");
        Console.WriteLine(result);
        return 0;
    }
    // Verifies approval and claims the plan for one run. Returns the digest.
    public static string Claim(string plan,DateTime expiresUtc){
        plan=Path.GetFullPath(plan);
        if(!File.Exists(plan))Fail("Plan not found: "+plan);
        CheckFresh(plan,expiresUtc);
        string digest=HashFile(plan),approved=ApprovedDigest(plan);
        if(approved==null)Fail("Plan is not approved. A person must run approve on it in a terminal first.");
        if(approved!=digest)Fail("Plan changed after approval. Create and approve a new plan.");
        try{
            using(var s=new FileStream(plan+AppliedSuffix,FileMode.CreateNew,FileAccess.Write,FileShare.None)){
                var b=new UTF8Encoding(false).GetBytes("{\"status\":\"running\",\"digest\":"+Escape(digest)+",\"started\":"+Escape(DateTime.UtcNow.ToString("o"))+"}");
                s.Write(b,0,b.Length);
            }
        }catch(IOException){Fail("Plan is already running or applied.");}
        return digest;
    }
    public static void WriteReceipt(string plan,string json){WriteAtomic(Path.GetFullPath(plan)+AppliedSuffix,json);}
    public static string ReadReceipt(string plan){
        string f=Path.GetFullPath(plan)+AppliedSuffix;
        if(!File.Exists(f))Fail("Plan has not been applied.");
        return File.ReadAllText(f);
    }
    public static void ClaimRollback(string plan,string json){
        plan=Path.GetFullPath(plan);
        try{
            using(var s=new FileStream(plan+RolledBackSuffix,FileMode.CreateNew,FileAccess.Write,FileShare.None)){
                var b=new UTF8Encoding(false).GetBytes(json);s.Write(b,0,b.Length);
            }
        }catch(IOException){Fail("Plan is already rolled back or rolling back.");}
    }
    public static void WriteRollback(string plan,string json){WriteAtomic(Path.GetFullPath(plan)+RolledBackSuffix,json);}
}
