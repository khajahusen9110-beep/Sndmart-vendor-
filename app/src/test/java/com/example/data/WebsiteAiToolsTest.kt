package com.example.data

import com.example.data.model.WebsiteAiAnswer
import com.example.data.model.WebsiteAiTools
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class WebsiteAiToolsTest {
    @Test fun tipsAreRead() {
        val a = WebsiteAiAnswer.parse("""{"tips":[{"title":"Naan par offer","why":"Naan 3 baar bika","step":"Offers tab mein flash sale"},{"title":"","why":"x"},{"title":"Photo daalein","why":null}],"left":7}""")
        assertEquals(2, a.tips.size)
        assertEquals("Naan 3 baar bika", a.tips[0].why)
        assertNull(a.tips[1].why)
        assertEquals(7, a.left)
        assertTrue(a.texts.isEmpty())
    }

    @Test fun seoOptionsComeAsTitleAndLine() {
        val a = WebsiteAiAnswer.parse("""{"options":[{"title":"Biryani House, Hubli","subtitle":"Order biryani online"}],"left":1}""")
        assertEquals("Biryani House, Hubli", a.texts[0].text)
        assertEquals("Order biryani online", a.texts[0].subtitle)
    }

    @Test fun postsKeepTheirLines() {
        val a = WebsiteAiAnswer.parse("""{"options":["Line one\nLine two\n#biryani"],"left":1}""")
        assertEquals(3, a.texts[0].text.lines().size)
    }

    @Test fun toolsAreRead() {
        val t = WebsiteAiTools.from("""{"allowed":true,"on":false,"daily_limit":150,"used_today":4,"plan_name":"Growth","tools_allowed":true,"tools_plan_name":"Growth",
            "products":[{"id":"p1","name":"Naan","has_description":false},{"id":"p2","name":"Biryani","has_description":true}]}""")
        assertTrue(t.chatAllowed); assertFalse(t.chatOn)
        assertEquals(150, t.chatDailyLimit); assertEquals(4, t.chatUsedToday)
        assertEquals(2, t.products.size); assertFalse(t.products[0].hasDescription)
        val free = WebsiteAiTools.from("""{"allowed":false,"on":false,"daily_limit":0,"used_today":0,"plan_name":"Growth","tools_allowed":false,"tools_plan_name":"Growth","products":[]}""")
        assertFalse(free.toolsAllowed)
        assertEquals("Growth", free.chatPlan)
    }

    @Test fun kannadaNamesAreRead() {
        val a = WebsiteAiAnswer.parse("""{"names":[{"kind":"product","id":"p1","name":"Rice","kn":"ಅಕ್ಕಿ"}],"left":3}""")
        assertEquals("ಅಕ್ಕಿ", a.names[0].kn)
        assertEquals("product", a.names[0].kind)
        assertTrue(WebsiteAiAnswer.parse("""{"left":1}""").names.isEmpty())
    }

    @Test fun aiPhotoIsRead() {
        val a = WebsiteAiAnswer.parse("""{"image":{"mime":"image/png","data":"iVBORw0KGgo="},"left":4}""")
        assertEquals("image/png", a.image!!.first)
        assertEquals("iVBORw0KGgo=", a.image!!.second)
        assertNull(WebsiteAiAnswer.parse("""{"left":1}""").image)
        val t = WebsiteAiTools.from("""{"photos_allowed":true,"products":[{"id":"p","name":"Ghee","has_photo":true}]}""")
        assertTrue(t.photosAllowed); assertTrue(t.products[0].hasPhoto)
    }
}
