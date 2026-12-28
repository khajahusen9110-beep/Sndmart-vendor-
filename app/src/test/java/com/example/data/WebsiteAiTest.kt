package com.example.data

import com.example.data.model.*
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class WebsiteAiTest {
    private val answer = """{"left":4,"from":"month","designs":[{"name":"Royal","how":"ರಾಯಲ್ ಲುಕ್","template":"bold","layout":"bold",
        "colors":{"primary":"#7a1f2b","accent":"#d4a24c","background":"#fdf8f0","text":"#2b1a12"},"font":"playfair","button_style":"square","menu_style":"list",
        "hero":{"style":"banner","title":"Biryani House","subtitle":"Ghar ka swad","button_text":"Order karein"},
        "look":{"header":"centered","cards":"shadow"},"labels":{"featured":"Khaas","menu":""},
        "sections":[{"type":"hero","visible":true},{"type":"menu","visible":true},{"type":"map","visible":false}]}]}"""

    @Test fun aDesignKeepsTheVendorsPhotosAndSpecials() {
        val a = WebsiteAiAnswer.parse(answer)
        assertEquals(4, a.left); assertEquals("ರಾಯಲ್ ಲುಕ್", a.designs.single().how)
        val mine = WebsiteDesign(heroImageUrl = "https://x/y.jpg", featuredProductIds = listOf("p1"), gallery = listOf("g1"), showSearch = false, labels = mapOf("about" to "Purana"))
        val d = a.designs.single().on(mine)
        assertEquals("https://x/y.jpg", d.heroImageUrl); assertEquals(listOf("p1"), d.featuredProductIds); assertEquals(listOf("g1"), d.gallery); assertFalse(d.showSearch)
        assertEquals("#7a1f2b", d.primary); assertEquals("centered", d.look["header"])
        val sent = d.toMap()
        assertEquals("bold", sent["template"]); assertEquals(mapOf("header" to "centered", "cards" to "shadow"), sent["look"])
        // every heading is sent, so headings of an older design (maybe in another language) do not stay
        assertEquals(mapOf("featured" to "Khaas", "menu" to "", "gallery" to "", "about" to "", "hours" to "", "contact" to "", "map" to "", "categories" to "", "highlights" to "", "steps" to ""), sent["labels"])
    }

    @Test fun aDesignWithoutLookSendsNone() {
        val sent = WebsiteDesign.from(JSONObject("""{"font":"lora","template":"classic"}"""))!!.toMap()
        assertFalse(sent.containsKey("look")); assertFalse(sent.containsKey("labels")); assertEquals("classic", sent["template"])
        assertFalse(WebsiteDesign().toMap().containsKey("template"))
    }

    @Test fun readsTexts() {
        assertEquals(listOf("Ek", "Do"), WebsiteAiAnswer.parse("""{"options":["Ek","","Do"],"left":0}""").texts.map { it.text })
        val b = WebsiteAiAnswer.parse("""{"options":[{"title":"Garma garam","subtitle":"Seedha ghar","button_text":""}],"left":1}""").texts.single()
        assertEquals("Seedha ghar", b.subtitle); assertNull(b.button)
    }

    @Test fun readsWhatIsLeft() {
        val l = WebsiteAiLeft.from(JSONObject("""{"month_limit":100,"month_left":3,"credits":25,"left":28,"costs":{"design":5,"write":1},"packs":[{"n":50,"price":99},{"n":100,"price":179}]}"""))!!
        assertEquals(28, l.left); assertEquals(listOf(CreditPack(50, 99), CreditPack(100, 179)), l.packs)
        assertEquals("5 credits", l.costLabel("design")); assertEquals("1 credit", l.costLabel("write")); assertEquals(1, l.cost("photo"))
        // an older server sends plain numbers: no packs to buy instead of a crash
        assertEquals(emptyList<CreditPack>(), WebsiteAiLeft.from(JSONObject("""{"month_left":3,"credits":0,"credit_price":2,"packs":[25,50]}"""))!!.packs)
        assertNull(WebsiteAiLeft.from(null))
    }
}
