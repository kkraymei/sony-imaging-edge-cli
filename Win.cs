using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
public static class Win {
 public delegate bool Callback(IntPtr h,IntPtr p);
 [DllImport("user32")] static extern bool EnumWindows(Callback cb,IntPtr p);
 [DllImport("user32")] static extern bool EnumChildWindows(IntPtr parent,Callback cb,IntPtr p);
 [DllImport("user32")] static extern uint GetWindowThreadProcessId(IntPtr h,out int pid);
 [DllImport("user32",CharSet=CharSet.Unicode)] static extern int GetWindowText(IntPtr h,StringBuilder b,int n);
 [DllImport("user32",CharSet=CharSet.Unicode)] static extern int GetClassName(IntPtr h,StringBuilder b,int n);
 [DllImport("user32")] public static extern int GetDlgCtrlID(IntPtr h);
 [DllImport("user32")] public static extern IntPtr GetMenu(IntPtr h);
 [DllImport("user32")] public static extern IntPtr GetSubMenu(IntPtr h,int i);
 [DllImport("user32")] public static extern int GetMenuItemCount(IntPtr h);
 [DllImport("user32")] public static extern int GetMenuItemID(IntPtr h,int i);
 [DllImport("user32",CharSet=CharSet.Unicode)] public static extern int GetMenuString(IntPtr h,int i,StringBuilder b,int n,int flags);
 [DllImport("user32")] public static extern bool PostMessage(IntPtr h,int m,IntPtr w,IntPtr l);
 [DllImport("user32")] public static extern bool IsWindowVisible(IntPtr h);
 [DllImport("user32")] public static extern IntPtr GetParent(IntPtr h);
 public static string Text(IntPtr h,bool cls=false){var b=new StringBuilder(512);if(cls)GetClassName(h,b,512);else GetWindowText(h,b,512);return b.ToString();}
 public static List<IntPtr> Windows(int pid,IntPtr parent=default(IntPtr)){
 var list=new List<IntPtr>();Callback cb=(h,p)=>{int id;GetWindowThreadProcessId(h,out id);if(id==pid)list.Add(h);return true;};
 if(parent==IntPtr.Zero)EnumWindows(cb,IntPtr.Zero);else EnumChildWindows(parent,cb,IntPtr.Zero);return list;}
}
