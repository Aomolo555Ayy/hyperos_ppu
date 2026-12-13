package ppu;

import android.content.pm.ApplicationInfo;
import android.content.res.AssetManager;
import android.content.res.Configuration;
import android.content.res.Resources;
import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.graphics.drawable.Drawable;
import android.os.IBinder;
import android.util.DisplayMetrics;

import java.io.BufferedReader;
import java.io.File;
import java.io.FileOutputStream;
import java.io.FileReader;
import java.io.OutputStreamWriter;
import java.io.Writer;
import java.lang.reflect.Constructor;
import java.lang.reflect.Method;

/**
 * 批量导出应用图标与显示名，供 WebUI 使用。
 *
 * 不依赖 Context：直接拿 PackageManager 的 binder 查 ApplicationInfo，
 * 再用 AssetManager 加载该 APK 的资源取 label / icon。
 *
 * 用法:
 *   CLASSPATH=icons.dex app_process /system/bin ppu.IconDump <iconDir> <size> <pkgList> <outJson>
 */
public class IconDump {

    private static Object sIpm;
    private static Method sGetAppInfo;

    private static Object serviceManagerGet(String name) throws Exception {
        Class<?> sm = Class.forName("android.os.ServiceManager");
        Method m = sm.getDeclaredMethod("getService", String.class);
        m.setAccessible(true);
        return m.invoke(null, name);
    }

    private static void initPm() throws Exception {
        Object binder = serviceManagerGet("package");
        Class<?> stub = Class.forName("android.content.pm.IPackageManager$Stub");
        Method asInterface = stub.getDeclaredMethod("asInterface", IBinder.class);
        asInterface.setAccessible(true);
        sIpm = asInterface.invoke(null, binder);

        for (Method m : sIpm.getClass().getMethods()) {
            if (!"getApplicationInfo".equals(m.getName())) continue;
            Class<?>[] p = m.getParameterTypes();
            if (p.length == 3 && p[0] == String.class && p[1] == long.class) {
                sGetAppInfo = m;
                break;
            }
        }
        if (sGetAppInfo == null) {
            for (Method m : sIpm.getClass().getMethods()) {
                if (!"getApplicationInfo".equals(m.getName())) continue;
                if (m.getParameterTypes().length == 3) { sGetAppInfo = m; break; }
            }
        }
        if (sGetAppInfo == null) throw new IllegalStateException("no getApplicationInfo");
        sGetAppInfo.setAccessible(true);
    }

    private static ApplicationInfo appInfo(String pkg) throws Exception {
        Class<?>[] p = sGetAppInfo.getParameterTypes();
        Object r;
        if (p[1] == long.class) r = sGetAppInfo.invoke(sIpm, pkg, 0L, 0);
        else r = sGetAppInfo.invoke(sIpm, pkg, 0, 0);
        return (ApplicationInfo) r;
    }

    private static Resources resourcesFor(ApplicationInfo ai) throws Exception {
        Class<?> amc = AssetManager.class;
        Constructor<?> ctor = amc.getDeclaredConstructor();
        ctor.setAccessible(true);
        AssetManager am = (AssetManager) ctor.newInstance();
        Method addAssetPath = amc.getDeclaredMethod("addAssetPath", String.class);
        addAssetPath.setAccessible(true);
        if (ai.sourceDir != null) addAssetPath.invoke(am, ai.sourceDir);
        if (ai.splitSourceDirs != null) {
            for (String s : ai.splitSourceDirs) {
                if (s != null) addAssetPath.invoke(am, s);
            }
        }
        Constructor<?> rc = Resources.class.getDeclaredConstructor(
                AssetManager.class, DisplayMetrics.class, Configuration.class);
        rc.setAccessible(true);
        return (Resources) rc.newInstance(am, null, null);
    }

    private static String labelOf(Resources res, ApplicationInfo ai) {
        try {
            if (ai.labelRes != 0 && res != null) {
                CharSequence cs = res.getText(ai.labelRes);
                if (cs != null && cs.length() > 0) return cs.toString();
            }
        } catch (Throwable ignored) { }
        try {
            if (ai.nonLocalizedLabel != null) return ai.nonLocalizedLabel.toString();
        } catch (Throwable ignored) { }
        return null;
    }

    private static Drawable iconOf(Resources res, ApplicationInfo ai) {
        try {
            if (ai.icon == 0 || res == null) return null;
            return res.getDrawable(ai.icon, null);
        } catch (Throwable ignored) { }
        try {
            if (ai.icon != 0 && res != null) return res.getDrawable(ai.icon);
        } catch (Throwable ignored) { }
        return null;
    }

    private static String jsonEscape(String s) {
        if (s == null) return "";
        StringBuilder sb = new StringBuilder(s.length() + 8);
        for (int i = 0; i < s.length(); i++) {
            char ch = s.charAt(i);
            switch (ch) {
                case '"': sb.append("\\\""); break;
                case '\\': sb.append("\\\\"); break;
                case '\n': sb.append("\\n"); break;
                case '\r': sb.append("\\r"); break;
                case '\t': sb.append("\\t"); break;
                default:
                    if (ch < 0x20) sb.append(String.format("\\u%04x", (int) ch));
                    else sb.append(ch);
            }
        }
        return sb.toString();
    }

    public static void main(String[] args) {
        if (args.length < 4) {
            System.err.println("usage: IconDump <iconDir> <size> <pkgList> <outJson>");
            return;
        }
        String iconDirPath = args[0];
        int size = 72;
        try { size = Integer.parseInt(args[1]); } catch (Throwable ignored) { }
        String pkgListPath = args[2];
        String outJson = args[3];

        try {
            initPm();
            File iconDir = new File(iconDirPath);
            if (!iconDir.exists()) iconDir.mkdirs();

            BufferedReader br = new BufferedReader(new FileReader(pkgListPath));
            StringBuilder sb = new StringBuilder(1 << 20);
            sb.append("{");
            String line;
            boolean first = true;
            int okIcon = 0, okLabel = 0, total = 0;

            while ((line = br.readLine()) != null) {
                String pkg = line.trim();
                if (pkg.isEmpty()) continue;
                total++;

                String label = null;
                boolean hasIcon = false;
                try {
                    ApplicationInfo ai = appInfo(pkg);
                    if (ai != null) {
                        Resources res = null;
                        try { res = resourcesFor(ai); } catch (Throwable ignored) { }

                        label = labelOf(res, ai);
                        File out = new File(iconDir, pkg + ".png");
                        if (!out.exists() || out.length() == 0) {
                            Drawable d = iconOf(res, ai);
                            if (d != null) {
                                Bitmap bmp = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888);
                                Canvas c = new Canvas(bmp);
                                d.setBounds(0, 0, size, size);
                                d.draw(c);
                                FileOutputStream fo = new FileOutputStream(out);
                                bmp.compress(Bitmap.CompressFormat.PNG, 90, fo);
                                fo.close();
                                bmp.recycle();
                            }
                        }
                        hasIcon = out.exists() && out.length() > 0;
                        if (hasIcon) okIcon++;
                        if (label != null) okLabel++;
                    }
                } catch (Throwable t) {
                    // 取不到的跳过，前端回退到字母图标
                }

                if (!first) sb.append(",");
                first = false;
                sb.append("\"").append(jsonEscape(pkg)).append("\":{\"n\":\"")
                  .append(jsonEscape(label != null ? label : pkg)).append("\",\"i\":")
                  .append(hasIcon ? 1 : 0).append("}");
            }
            br.close();
            sb.append("}");

            Writer w = new OutputStreamWriter(new FileOutputStream(outJson), "UTF-8");
            w.write(sb.toString());
            w.close();
            System.out.println("done total=" + total + " icon=" + okIcon + " label=" + okLabel);
        } catch (Throwable t) {
            t.printStackTrace();
            System.exit(2);
        }
        System.exit(0);
    }
}
