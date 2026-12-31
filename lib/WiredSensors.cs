using System;
using System.Linq;
using System.Runtime.InteropServices;

namespace VrLink {
    public static class Devices {
        [DllImport("cfgmgr32.dll", CharSet=CharSet.Unicode)]
        static extern int CM_Get_Device_ID_List_SizeW(out uint count, string filter, uint flags);
        [DllImport("cfgmgr32.dll", CharSet=CharSet.Unicode)]
        static extern int CM_Get_Device_ID_ListW(string filter, [Out] char[] buffer, uint count, uint flags);

        public static string[] Usb() {
            const uint presentEnumerator = 0x101;
            for (int attempt=0; attempt<3; attempt++) {
                uint count;
                if (CM_Get_Device_ID_List_SizeW(out count,"USB",presentEnumerator)!=0) break;
                var buffer=new char[count];
                if (CM_Get_Device_ID_ListW("USB",buffer,count,presentEnumerator)==0)
                    return new string(buffer).Split(new[]{'\0'},StringSplitOptions.RemoveEmptyEntries)
                        .Where(id=>id.StartsWith(@"USB\VID_",StringComparison.OrdinalIgnoreCase)
                            && id.IndexOf("&MI_",StringComparison.OrdinalIgnoreCase)<0).ToArray();
            }
            return null;
        }

        // DISPLAYCONFIG_PATH_INFO. Only the target adapter, target ID and technology are used.
        [StructLayout(LayoutKind.Explicit, Size=72)]
        struct Path {
            [FieldOffset(20)] public long Adapter;
            [FieldOffset(28)] public uint Target;
            [FieldOffset(36)] public int Technology;
        }
        [DllImport("user32.dll")]
        static extern int GetDisplayConfigBufferSizes(uint flags,out uint paths,out uint modes);
        [DllImport("user32.dll")]
        static extern int QueryDisplayConfig(uint flags,ref uint paths,[Out] Path[] buffer,
            ref uint modes,[Out] byte[] modeInfo,IntPtr topology);

        public static string[] DisplayPort() {
            const uint active=2;
            for (int attempt=0; attempt<3; attempt++) {
                uint paths,modes;
                if (GetDisplayConfigBufferSizes(active,out paths,out modes)!=0) break;
                var buffer=new Path[paths];
                if (QueryDisplayConfig(active,ref paths,buffer,ref modes,new byte[64*modes],IntPtr.Zero)==0)
                    return buffer.Take((int)paths).Where(p=>p.Technology==10)
                        .Select(p=>p.Adapter+"/"+p.Target).ToArray();
            }
            return null;
        }
    }

    // Windows x64 OpenVR C ABI, headers/openvr_capi.h in ValveSoftware/openvr.
    [StructLayout(LayoutKind.Explicit, Size=192)]
    public struct Timing {
        [FieldOffset(0)] public uint Size;
        [FieldOffset(4)] public uint Index;
        [FieldOffset(8)] public uint Presents;
        [FieldOffset(16)] public uint Dropped;
        [FieldOffset(20)] public uint Flags;
        [FieldOffset(40)] public float Gpu;
        [FieldOffset(44)] public float CompositorGpu;
        [FieldOffset(48)] public float CompositorCpu;
        [FieldOffset(76)] public float PosesReady;
        [FieldOffset(80)] public float FrameReady;
    }

    public sealed class Frames {
        public int Count, Reprojected;
        public long Dropped, Missing;
        public double Cpu, Gpu, CompositorCpu, CompositorGpu;
        uint? last;
        public Frames(uint? previous=null) { last=previous; }
        public void Add(Timing f) {
            if (last.HasValue) {
                int distance=unchecked((int)(f.Index-last.Value));
                if (distance<=0) return;
                Missing+=distance-1;
            }
            last=f.Index;
            Count++;
            Dropped+=f.Dropped;
            // Async reprojection enabled (bit 2) alone doesn't mean a frame was reprojected.
            if ((f.Flags & 11)!=0 || f.Presents>1) Reprojected++;
            Cpu+=Math.Max(0,f.FrameReady-f.PosesReady)+f.CompositorCpu;
            Gpu+=f.Gpu;
            CompositorCpu+=f.CompositorCpu;
            CompositorGpu+=f.CompositorGpu;
        }
        public Frames Next() { return new Frames(last); }
    }

    public sealed class Compositor : IDisposable {
        delegate uint Init(ref int error,int application);
        delegate void Shutdown();
        delegate IntPtr GetInterface(string version,ref int error);
        delegate uint GetTimings(IntPtr frames,uint count);
        IntPtr library;
        Shutdown shutdown;
        GetTimings read;
        Timing[] buffer=new Timing[128];
        Frames bucket=new Frames();
        T Export<T>(string name) where T:Delegate {
            return Marshal.GetDelegateForFunctionPointer<T>(NativeLibrary.GetExport(library,name));
        }

        public Compositor(string path) {
            if (RuntimeInformation.ProcessArchitecture!=Architecture.X64) throw new PlatformNotSupportedException();
            library=NativeLibrary.Load(path);
            try {
                var close=Export<Shutdown>("VR_ShutdownInternal");
                var get=Export<GetInterface>("VR_GetGenericInterface");
                int error=0;
                Export<Init>("VR_InitInternal")(ref error,3); // VRApplication_Background
                if (error!=0) throw new InvalidOperationException("SteamVR unavailable: "+error);
                shutdown=close;
                // GetSubmitTexture was inserted before Submit in IVRCompositor_029.
                foreach (int version in new[]{29,28}) {
                    error=0;
                    var table=get("FnTable:IVRCompositor_0"+version,ref error);
                    if (error!=0 || table==IntPtr.Zero) continue;
                    var ptr=Marshal.ReadIntPtr(table,(version==29?11:10)*IntPtr.Size);
                    read=Marshal.GetDelegateForFunctionPointer<GetTimings>(ptr);
                    Poll();
                    Take(); // discard the compositor's history from before this session
                    return;
                }
                throw new NotSupportedException("Unsupported compositor interface");
            } catch { Dispose(); throw; }
        }
        public void Poll() {
            buffer[0].Size=(uint)Marshal.SizeOf<Timing>();
            var handle=GCHandle.Alloc(buffer,GCHandleType.Pinned);
            try {
                uint count=read(handle.AddrOfPinnedObject(),(uint)buffer.Length);
                for(int i=0;i<count;i++) bucket.Add(buffer[i]);
            } finally { handle.Free(); }
        }
        public Frames Take() {
            var result=bucket;
            bucket=result.Next();
            return result;
        }
        public void Dispose() {
            if (shutdown!=null) { shutdown(); shutdown=null; }
            if (library!=IntPtr.Zero) { NativeLibrary.Free(library); library=IntPtr.Zero; }
        }
    }
}
