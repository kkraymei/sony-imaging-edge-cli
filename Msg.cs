using System;
using System.Runtime.InteropServices;
using System.Text;
public static class Msg {
 [DllImport("user32",CharSet=CharSet.Unicode,EntryPoint="SendMessageW")] public static extern int Send(IntPtr h,int m,int w,IntPtr l);
 [DllImport("user32",CharSet=CharSet.Unicode,EntryPoint="SendMessageW")] public static extern int Write(IntPtr h,int m,int w,string l);
 [DllImport("user32",CharSet=CharSet.Unicode,EntryPoint="SendMessageW")] public static extern int Read(IntPtr h,int m,int w,StringBuilder l);
 [DllImport("user32")] public static extern bool IsWindowEnabled(IntPtr h);
}
