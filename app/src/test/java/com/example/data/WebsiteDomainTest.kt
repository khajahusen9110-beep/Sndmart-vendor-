package com.example.data

import com.example.data.model.WebsiteDomain
import com.example.util.WebsiteLinks
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class WebsiteDomainTest {
    @Test fun onlySndmartWebsitesOpenInThePreview() {
        listOf("https://biryani-house.sndmart.in/?preview=abc", "https://sndmart.in/", "HTTPS://A.SNDMART.IN/x").forEach { assertTrue(it, WebsiteLinks.opensInPreview(it)) }
        listOf("http://biryani-house.sndmart.in/", "https://sndmart.in.evil.com/", "https://evilsndmart.in/", "https://sndmart.in@evil.com/", "https://a@sndmart.in/",
            "https://sndmart.in:8443/", "file:///etc/hosts", "javascript:alert(1)", "about:blank", "", "https://evil.com/?x=.sndmart.in").forEach { assertFalse(it, WebsiteLinks.opensInPreview(it)) }
    }

    @Test fun otherLinksOpenOutside() {
        listOf("tel:+919000000011", "https://wa.me/919000000011", "https://www.google.com/maps?q=1,2").forEach { assertTrue(it, WebsiteLinks.opensOutside(it)) }
        listOf("intent://x#Intent;end", "file:///x", "javascript:alert(1)", "content://x", "not a link").forEach { assertFalse(it, WebsiteLinks.opensOutside(it)) }
    }

    @Test fun readsTheDomain() {
        val d = WebsiteDomain.parse("""{"domain":"biryanihouse.in","host":"www.biryanihouse.in","status":"pending","verified":false,"allowed":true,"note":null,"automatic":true,
            "forward_from":"biryanihouse.in","records":[{"type":"CNAME","name":"www","value":"stores.sndmart.in"}]}""")!!
        assertEquals("www.biryanihouse.in", d.host)
        assertTrue(d.automatic)
        assertEquals("www", d.records.single().name)
        val none = WebsiteDomain.parse("""{"domain":null,"host":null,"status":"none","allowed":false,"records":[]}""")!!
        assertNull(none.host)
        assertNull(WebsiteDomain.parse("null"))
    }
}
