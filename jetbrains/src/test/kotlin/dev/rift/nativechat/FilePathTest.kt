package dev.rift.nativechat

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Test

class FilePathTest {
    @Test
    fun projectFilesStayProjectFiles() {
        assertNull(FilePath.outside("lib/a.dart", "/u/me/app", "/u/me"))
        assertNull(FilePath.outside("/u/me/app/lib/a.dart", "/u/me/app", "/u/me"))
        assertNull(FilePath.outside("c:\\src\\App\\a.dart", "C:/src/app", "C:\\Users\\me"))
    }

    @Test
    fun filesElsewhereGiveTheirAbsolutePath() {
        assertEquals("/tmp/shot.png", FilePath.outside("/tmp/shot.png", "/u/me/app", "/u/me"))
        assertEquals("/u/me/app2/a.dart", FilePath.outside("/u/me/app2/a.dart", "/u/me/app", "/u/me"))
        assertEquals("/u/me/app/a.dart", FilePath.outside("~/app/a.dart", "/u/me/app", "/u/me"))
        assertEquals("/u/me/shot.png", FilePath.outside("~/shot.png", "/u/me/app", "/u/me"))
        assertEquals("C:\\Temp\\shot.png", FilePath.outside("C:\\Temp\\shot.png", "C:/src/app", "C:\\Users\\me"))
    }

    @Test
    fun imageTargetsBecomePaths() {
        assertEquals("/tmp/my shot+1.png", imagePath("/tmp/my%20shot+1.png"))
        assertEquals("/tmp/100%.png", imagePath("file:///tmp/100%.png"))
        assertEquals("C:/Temp/x.png", imagePath("file:///C:/Temp/x.png"))
    }

    @Test
    fun imagesAndOutsidePathsAreLinked() {
        assertEquals("Saved [`/tmp/shot.png`](file:///tmp/shot.png).", md("Saved `/tmp/shot.png`."))
        assertEquals("See [~/Desktop/plan.pdf](file://~/Desktop/plan.pdf)", md("See ~/Desktop/plan.pdf"))
        assertEquals("![Shot](/tmp/shot.png)", md("![Shot](/tmp/shot.png)"))
    }
}
