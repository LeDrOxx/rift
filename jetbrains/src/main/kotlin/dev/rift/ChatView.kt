package dev.rift

/** Where the plugin delivers host→chat messages (same JSON the web chat receives via window.postMessage). */
interface ChatView { fun deliver(json: String) }
