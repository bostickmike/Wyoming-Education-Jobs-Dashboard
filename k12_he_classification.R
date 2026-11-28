# State-specific classification helpers. The shared classifier (position,
# subject, broad category, HE job type and faculty category, title encoding
# and detail, posted pay, placeholders) lives in the edjobs package since
# phase 2 of the package migration (2026-11-11; edjobs 0.3.0), and this file
# attaches it, so every script that sources this file still gets the whole
# classifier. A change to classification belongs in edjobs, not here.
#
# Kept here: this state's district and institution name corrections
# (canonicalize_k12_district(), canonicalize_he_institution()) and the K-12
# posting-identity code, which differs between the states.

suppressMessages(library(dplyr))
suppressMessages(library(edjobs))

# ---------------------------------------------------------------------------
# K-12
# ---------------------------------------------------------------------------

# Fixes known misspellings of district names at the source so the same
# district doesn't get silently split into two "different" districts in the
# dashboard's dropdowns/trend lines.
canonicalize_k12_district <- function(district) {
  dplyr::case_when(
    district == "Hot Springs School District 1" ~ "Hot Springs County School District 1",
    district == "Crook County school District 1" ~ "Crook County School District 1",
    district == "Albany Count School District 1" ~ "Albany County School District 1",
    district == "Campbell County Scholl District 1" ~ "Campbell County School District 1",
    district == "Converse County School Distrcit 2" ~ "Converse County School District 2",
    district == "Fremont County School District #21" ~ "Fremont County School District 21",
    district == "Washakie County School District No.1" ~ "Washakie County School District 1",
    district == "Cabon County School District 2" ~ "Carbon County School District 2",   # WSBA, 2026-10-30
    district == "Laramie Montesorri School" ~ "Laramie Montessori Charter School",  # Paylocity, 2026-11-09
    TRUE ~ district
  )
}

# A run's K-12 posting_id: edjobs k12_posting_identity() (since 0.115.0; the rule for every state, Mike 2026-11-28:
# a posting's own link, else district + board + title + posted date, numbered within the run), with the district
# canonicalized for the ID only. Rows identical in every column are one posting and share one ID (the distinct()
# after it drops the copies: Sweetwater SD1's AppliTrack listing repeats an opening once per building). Called on
# every row of the run before anything is dropped, in the Rmd before the archive is written and in the rebuild on
# the archive as read, so both number the same rows in the same order. A rebuild passes each stored ID back in
# (`posting_id`): a link or source ID is kept, a stored fallback ("fb | ...", or "fallback | ..." from before
# 2026-11-28) is built again from the fields. Replaced build_k12_posting_id() (district + url + title + location +
# posted date, unnumbered) on 2026-11-28: claude-notes/2026-11-28_gap2-wy-weekly/README.md.
wy_k12_posting_id <- function(rows) {
  if (!nrow(rows)) return(character(0))
  for (col in c("posting_id", "date_posted", "location")) if (!col %in% names(rows)) rows[[col]] <- NA_character_
  key <- do.call(paste, c(lapply(rows, as.character), sep = "\r"))
  first <- !duplicated(key)
  u <- rows[first, , drop = FALSE]
  u$District <- canonicalize_k12_district(u$District)
  id <- k12_posting_identity(u)$Posting_ID
  id[match(key, key[first])]
}

# Keeps the first row per posting_id. Runs right after the byte-identical
# distinct(), to catch rows that wy_k12_posting_id() treats as one posting but
# distinct() doesn't: one posting's link or source ID on two rows with
# differing text (a board's link and a WSBA copy of it, 2026-11-27). Until
# 2026-11-28 also fallback rows differing only in case or whitespace; the
# numbered fallback keeps those apart. Left in, those inflate k12_district_weekly_totals (a raw count()) and
# fail test-weekly-data-quality.R's posting_id-uniqueness gate, which
# blocked the 2026-09-25 weekly run. The dropped rows are written to stderr
# so the CI log shows which source produced them.
collapse_duplicate_posting_ids <- function(df, label = "K-12 postings") {
  dup <- duplicated(df$posting_id)
  if (any(dup)) {
    ids <- unique(df$posting_id[dup])
    cat(sprintf("%s: collapsing %d row(s) that share a posting_id with an earlier row:\n",
                label, sum(dup)), file = stderr())
    # One line per dropped row (district | title | posting_id), at most 20: whole rows ran to hundreds of lines in a
    # rebuild, and a test worker blocked writing them (2026-11-28).
    shown <- utils::head(which(dup), 20)
    cat(sprintf("  %s | %s | %s\n", df$District[shown], df$title[shown], df$posting_id[shown]), sep = "", file = stderr())
    if (sum(dup) > 20) cat(sprintf("  ... and %d more\n", sum(dup) - 20), file = stderr())
  }
  df[!dup, , drop = FALSE]
}

# ---------------------------------------------------------------------------
# Posted pay
# ---------------------------------------------------------------------------

# ---------------------------------------------------------------------------
# Higher Ed
# ---------------------------------------------------------------------------

# Fixes the "Commmunity" (triple-m) misspelling that Eastern Wyoming
# Community College's scrape block used until it was corrected at the
# source; without this, the college's pre-2026-01-09 history and its
# current postings silently split into two different "institutions" the
# next time the full archive gets rebuilt.
canonicalize_he_institution <- function(institution) {
  dplyr::case_when(
    institution == "Eastern Wyoming Commmunity College" ~ "Eastern Wyoming Community College",
    TRUE ~ institution
  )
}

# ---------------------------------------------------------------------------
# Per-posting job IDs (posting_spells.R; remove_wsba_direct_duplicates()).
# ---------------------------------------------------------------------------
# k12_link_posting_id() (a per-posting ID from the link, keyed by platform and number) is in edjobs since
# 0.13.0, shared with MT and the daily presence check.

# k12_source_posting_id() (a stored source posting_id in the link ID's form) is in edjobs since 0.115.0.
