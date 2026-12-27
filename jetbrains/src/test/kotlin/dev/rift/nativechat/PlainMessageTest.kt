package dev.rift.nativechat

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Test

class PlainMessageTest {
    @Test
    fun keepsStructureAndDropsFormatting() {
        val quote = "Great, **everything** works.\n\n1. Which `fulfillmentStatus` values?\n2. See [the doc](https://example.com/a) and https://x.dev\n   - snake_case_name\n\n```sh\nnpm **test**\n```"
        assertEquals(
            "Great, everything works.\n\n1. Which fulfillmentStatus values?\n2. See the doc (https://example.com/a) and https://x.dev\n   - snake_case_name\n\nnpm **test**",
            plainMessage(quote)
        )
    }

    @Test
    fun formattedVersion() {
        assertEquals(
            "<p>Hi <strong>you</strong> &amp; <code>x&lt;y</code><br>next</p><ol><li>one</li><li>see <a href=\"https://x.dev\">it</a></li><ul><li>sub</li></ul></ol><p>end</p>",
            htmlMessage("Hi **you** & `x<y`\nnext\n\n1. one\n2. see [it](https://x.dev)\n   - sub\n\nend")
        )
    }

    @Test
    fun imagesKeepOnlyTheirName() {
        assertEquals("See Home screen here", plainMessage("See ![Home screen](/tmp/shot.png) here"))
        assertEquals("<p>See</p><p>Home screen</p><p>here</p>", htmlMessage("See ![Home screen](/tmp/shot.png) here"))
    }

    @Test
    fun fileLinksKeepOnlyTheirName() {
        assertEquals("Open main.dart, please", plainMessage(MarkdownHelper.prepareMarkdown("Open `main.dart`, please")))
    }
}
