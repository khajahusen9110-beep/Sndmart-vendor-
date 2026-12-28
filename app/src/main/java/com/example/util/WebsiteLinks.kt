package com.example.util

import java.net.URI

/** Which links may open inside the app's website preview. Plain Kotlin, so it is unit tested. */
object WebsiteLinks {
    const val BASE_DOMAIN = "sndmart.in"

    private fun parts(url: String): URI? = try { URI(url.trim()) } catch (_: Exception) { null }

    /** Only https pages of sndmart.in and its website addresses (no other port, no user name in the link). */
    fun opensInPreview(url: String): Boolean {
        val u = parts(url) ?: return false
        val host = u.host?.lowercase() ?: return false
        return u.scheme.equals("https", ignoreCase = true) && u.userInfo == null && u.port == -1 && (host == BASE_DOMAIN || host.endsWith(".$BASE_DOMAIN"))
    }

    /** Links that open in their own app: calls, WhatsApp, maps, Instagram and other web pages. */
    fun opensOutside(url: String): Boolean = parts(url)?.scheme?.lowercase() in setOf("https", "tel", "mailto", "whatsapp", "geo")
}

/** Where to add the DNS record, for the domain companies most shops use. */
data class DomainCompany(val name: String, val steps: List<String>) {
    companion object {
        val ALL = listOf(
            DomainCompany("Hostinger", listOf("hpanel.hostinger.com kholein aur login karein", "Domains, phir apne domain par Manage", "DNS / Nameservers kholein", "Pehle se \"www\" naam ka record ho to use Delete karein", "Type CNAME chunein, Name aur Target neeche se copy karein, Add Record")),
            DomainCompany("GoDaddy", listOf("dcc.godaddy.com kholein aur login karein", "Apna domain chunein, phir DNS", "Pehle se \"www\" ka CNAME ho to uske pencil par, warna Add New Record", "Type CNAME, Name aur Value neeche se copy karein", "Save")),
            DomainCompany("BigRock", listOf("myaccount.bigrock.in par login karein", "Domains, apna domain, phir DNS Management", "CNAME Records, phir Add CNAME Record", "Host Name aur Value neeche se copy karein, Add Record")),
            DomainCompany("Namecheap", listOf("namecheap.com par login karein", "Domain List, Manage, phir Advanced DNS", "Purana \"www\" record hatayein", "Add New Record: CNAME, Host aur Value neeche se copy karein", "Hare tick se save karein")),
            DomainCompany("Doosra", listOf("Jahan se domain khareeda wahan login karein", "DNS, DNS Zone ya Name Server settings dhoondhein", "\"www\" naam ka purana record hatayein", "Naya CNAME record: Name aur Value neeche se copy karein", "Save karein"))
        )
    }
}
