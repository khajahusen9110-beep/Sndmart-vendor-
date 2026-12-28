package com.example.data

import com.example.data.model.*
import com.example.ui.VendorLabels
import com.example.util.WebsiteIdeas
import org.junit.Assert.*
import org.junit.Test

class WebsiteCategoriesTest {
    private val categories = ("kirana dairy stationery baby_kids pets beauty home_kitchen hardware electrical plumbing sports_toys automobile agri pooja cleaning ice_cream " +
        "vegetables_fruits dry_fruits meat_fish bakery_sweets gifts_flowers personalised printing electronics footwear jewellery watches bags furniture").split(" ")

    @Test fun everyCategoryHasItsOwnIdeas() {
        assertEquals(categories.toSet(), WebsiteIdeas.BY_CATEGORY.keys)
        assertEquals(29, categories.size)
        WebsiteIdeas.BY_CATEGORY.forEach { (k, i) ->
            assertEquals(k, 3, i.looks.size)
            assertTrue(k, i.line.length in 5..60 && i.specs.size in 3..8 && i.specs.all { it.isNotBlank() && it.length <= 30 })
        }
        assertTrue(WebsiteIdeas.forShop(null).looks.isNotEmpty())
        assertTrue(WebsiteIdeas.forShop("something new").specs.isNotEmpty())
    }

    @Test fun vegFilterOnlyWhereItMakesSense() {
        assertTrue(WebsiteIdeas.showsVegFilter(false, null))
        assertTrue(WebsiteIdeas.showsVegFilter(true, "bakery_sweets"))
        assertFalse(WebsiteIdeas.showsVegFilter(true, "footwear"))
    }

    private val state = """{"draft":{"layout":"catalog","template":"electronics","highlights":["warranty","gst_bill"],"look":{"tiles":"icon"},"labels":{"categories":"Gadgets","steps":"Kaise lein"},
        "sections":[{"type":"hero","visible":true},{"type":"categories","visible":true},{"type":"menu","visible":true}]},
        "templates":[{"key":"electronics","name":"Tech Zone","layout":"catalog","recommended":true,"defaults":{"colors":{"primary":"#2563eb","accent":"#22d3ee","background":"#f8faff"}}},
                     {"key":"fresh","name":"Fresh","layout":"classic","recommended":false,"defaults":{}}],
        "highlight_options":[{"key":"warranty","text":"Brand warranty","suggested":true},{"key":"eggless","text":"Eggless options","suggested":false}],"preview_url":"x"}"""

    @Test fun designKeepsPromisesNewSectionsAndHeadings() {
        val s = WebsiteDesignState.parse(state)!!
        assertEquals(listOf("warranty", "gst_bill"), s.draft.highlights)
        assertEquals(listOf(true, false), s.highlightOptions.map { it.suggested })
        assertEquals(listOf(true, false), s.templates.map { it.forMyCategory })
        assertEquals("#22d3ee", s.templates[0].accent)
        val sent = s.draft.toMap()
        assertEquals(listOf("warranty", "gst_bill"), sent["highlights"])
        val labels = sent["labels"] as Map<*, *>
        assertEquals("Gadgets", labels["categories"]); assertEquals("Kaise lein", labels["steps"]); assertEquals("", labels["highlights"])
        assertEquals(mapOf("tiles" to "icon"), sent["look"])
        assertEquals(12, WebsiteDesign.SECTION_TYPES.toSet().size)
        assertTrue(WebsiteDesign.LABEL_KEYS.all { it in WebsiteDesign.SECTION_TYPES })
    }

    @Test fun anAiDesignKeepsWhatTheShopPromises() {
        val now = WebsiteDesignState.parse(state)!!.draft
        val ai = WebsiteAiDesign("Neon", null, WebsiteDesign(primary = "#111111"))
        assertEquals(now.highlights, ai.on(now).highlights)
        assertEquals("#111111", ai.on(now).primary)
    }

    @Test fun productDetailsAreCleanedBeforeSaving() {
        val d = ProductDetails.parse("""{"photos":["https://a/1.jpg"],"specs":[{"k":"RAM","v":"6 GB"}]}""")
        assertEquals(listOf("RAM" to "6 GB"), d.specs)
        val body = d.copy(specs = d.specs + listOf(" Size " to " 6 inch ", "Colour" to "", "" to "x")).toBody("p1")
        assertEquals("p1", body["p_product_id"])
        assertEquals(listOf(mapOf("k" to "RAM", "v" to "6 GB"), mapOf("k" to "Size", "v" to "6 inch")), body["p_specs"])
        assertEquals(listOf("https://a/1.jpg"), body["p_photos"])
        assertEquals(ProductDetails(), ProductDetails.parse("""{"photos":[],"specs":[]}"""))
    }

    @Test fun brandIsSentOnlyWhenAsked() {
        assertFalse(ProductCustomization().shopMap().containsKey("brand"))
        assertEquals("Samsung", ProductCustomization(brand = " Samsung ").shopMap()["brand"])
        assertEquals("sndmart", ProductCustomization(brand = "  ").shopMap()["brand"])
        assertEquals("sndmart", ProductCustomization(brand = "veg_market").shopMap()["brand"])
        assertNull(Product(brand = "sndmart").brandName)
        assertEquals("Bata", Product(brand = "Bata").brandName)
    }

    @Test fun websiteKnowsItsCategoryAndWhetherTheAppHasIt() {
        val w = MyWebsite.from("""{"eligible":true,"category":{"key":"footwear","name":"Footwear"},"in_app":false}""")
        assertEquals("footwear", w.categoryKey); assertEquals("Footwear", w.categoryName); assertFalse(w.inApp)
        val old = MyWebsite.from("""{"eligible":true}""")
        assertNull(old.categoryKey); assertTrue(old.inApp)
        assertEquals("watches", VendorLabels.forShop("specs", "Watches", "watches").categoryKey)
    }
}
