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
            DomainCompany("Hostinger", listOf("Open hpanel.hostinger.com and log in", "Domains, then Manage next to your domain", "Open DNS / Nameservers", "If there is already a record named \"www\", delete it", "Choose type CNAME, copy the Name and Target from below, then Add Record")),
            DomainCompany("GoDaddy", listOf("Open dcc.godaddy.com and log in", "Choose your domain, then DNS", "If there is already a \"www\" CNAME, tap its pencil; if not, Add New Record", "Type CNAME, copy the Name and Value from below", "Save")),
            DomainCompany("BigRock", listOf("Log in at myaccount.bigrock.in", "Domains, your domain, then DNS Management", "CNAME Records, then Add CNAME Record", "Copy the Host Name and Value from below, then Add Record")),
            DomainCompany("Namecheap", listOf("Log in at namecheap.com", "Domain List, Manage, then Advanced DNS", "Delete the old \"www\" record", "Add New Record: CNAME, copy the Host and Value from below", "Save with the green tick")),
            DomainCompany("Other", listOf("Log in where you bought the domain", "Find the DNS, DNS Zone or Name Server settings", "Delete the old record named \"www\"", "New CNAME record: copy the Name and Value from below", "Save"))
        )
    }
}
