// This folder holds the chat's rules number 1, exactly as release 0.3.0 ran them.
//
// A workspace that was started under rules 1 keeps running them until every company on it runs a
// release that knows the next rules. Until then each company's peer must compute exactly what the
// others compute, so nothing here may change: a company that ran different code would get
// different results, and its transactions would stop counting.
package main
