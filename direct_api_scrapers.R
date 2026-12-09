# Direct HTTP/API scrapers replacing RSelenium browser automation.
#
# Every institution/platform previously scraped via RSelemium + Firefox +
# geckodriver turned out to have a plain-HTTP path once actually
# investigated: a public JSON API (UW), an explicitly-published Atom feed
# (Eastern/Sheridan/Northwest, all on the same PeopleAdmin platform), an
# internal AJAX endpoint the site's own JS calls (LCCC/Casper/Central/
# Gillette/Western, all NEOGOV), a separate unprotected API host behind
# the same domain's Incapsula-protected UI (SchoolSpring), and a
# script-injection endpoint whose payload is plain embedded HTML
# (Applitrack). TedK12 already used plain rvest with no browser and needed
# no change. None of the functions below launch a browser.
#
# Each source is split into a fetch_*() function (does the HTTP call, the
# only part that needs live network) and a parse_*() function (pure logic
# on already-fetched text/JSON, testable against a static fixture with no
# network at all).
#
# TedK12 (fetch_tedk12_postings() below) was believed to need no change
# from plain rvest with no browser -- turned out to be wrong (found
# 2026-08-06): TedK12/PowerSchool Hire serves genuinely different content
# depending on the request's User-Agent, not just a plain "no browser
# needed" static page. See fetch_tedk12_postings()'s own comment for the
# full story.

suppressMessages({
  library(httr2)
  library(jsonlite)
  library(xml2)
  library(rvest)
  library(dplyr)
})
# The AppliTrack, SchoolSpring detail/ending, PeopleAdmin pay/date and NEOGOV card-pay
# functions moved to the edjobs package in phase 3 (2026-11-11); attached here so every
# script that sources this file still has them. Fix those in edjobs.
suppressMessages(library(edjobs))

# ---------------------------------------------------------------------------
# University of Wyoming -- Oracle Cloud HCM Recruiting REST API
# ---------------------------------------------------------------------------

# Oracle's API caps at 25 results per page regardless of the requested
# `limit`, so this pages via `offset` until it has everything
# `TotalJobsCount` says exists. Oracle applies both pagination parameters
# only when they are finder arguments; top-level query arguments are ignored.
uw_finder <- function(site_number, limit, offset) {
  paste0(
    "findReqs;siteNumber=", site_number,
    ",limit=", as.integer(limit),
    ",offset=", as.integer(offset)
  )
}

fetch_uw_postings <- function(
    api_base = "https://eeik.fa.us2.oraclecloud.com/hcmRestApi/resources/latest/recruitingCEJobRequisitions",
    ui_base = "https://eeik.fa.us2.oraclecloud.com/hcmUI/CandidateExperience/en/sites/CX_1",
    site_number = "CX_1",
    page_size = 25,
    fetch_pay = TRUE,
    detail_delay = 0.2) {
  all_pages <- list()
  offset <- 0
  total <- NA_integer_
  seen_page_signatures <- character(0)
  seen_ids <- character(0)

  repeat {
    resp <- request(api_base) %>%
      req_url_query(
        onlyData = "true",
        expand = "requisitionList",
        finder = uw_finder(site_number, page_size, offset)
      ) %>%
      perform_with_retry()

    parsed <- resp_body_json(resp, simplifyVector = TRUE)
    item <- parsed$items[1, ]
    total <- as.integer(item$TotalJobsCount)

    reqs <- item$requisitionList[[1]]
    if (is.null(reqs) || nrow(reqs) == 0) break

    ids <- as.character(reqs$Id)
    if (anyNA(ids) || any(!nzchar(ids))) {
      stop("UW Oracle pagination returned a requisition without an Id at offset ", offset)
    }

    page_signature <- paste(ids, collapse = "\r")
    if (page_signature %in% seen_page_signatures) {
      stop(
        "UW Oracle pagination repeated a page at offset ", offset,
        "; refusing to emit duplicate postings."
      )
    }

    repeated_ids <- intersect(ids, seen_ids)
    if (length(repeated_ids) > 0) {
      stop(
        "UW Oracle pagination repeated requisition Id(s) at offset ", offset, ": ",
        paste(repeated_ids, collapse = ", "),
        "; refusing to emit duplicate postings."
      )
    }

    all_pages[[length(all_pages) + 1]] <- reqs
    seen_page_signatures <- c(seen_page_signatures, page_signature)
    seen_ids <- c(seen_ids, ids)
    offset <- offset + nrow(reqs)
    if (offset >= total) break
  }

  if (length(all_pages) == 0) {
    return(data.frame(Title = character(0), Location = character(0),
                       Posted_Date = character(0), Link = character(0),
                       stringsAsFactors = FALSE))
  }

  reqs <- bind_rows(all_pages)
  postings <- parse_uw_requisitions(reqs, ui_base)
  if (!fetch_pay) return(ensure_posted_pay_columns(postings))

  # The list carries no pay; each requisition's detail record (the call the
  # posting page makes) has a "Posted Salary Range" field. One request per
  # posting, spaced out; a failed call leaves only that posting's pay blank.
  detail_base <- sub("recruitingCEJobRequisitions$", "recruitingCEJobRequisitionDetails", api_base)
  pay <- dplyr::bind_rows(lapply(as.character(reqs$Id), function(id) {
    Sys.sleep(detail_delay)
    tryCatch({
      resp <- request(detail_base) %>%
        req_url_query(onlyData = "true", expand = "requisitionFlexFields",
                      finder = paste0('ById;Id="', id, '",siteNumber=', site_number)) %>%
        perform_with_retry()
      parse_uw_posting_pay(resp_body_string(resp))
    }, error = function(e) parse_uw_posting_pay(NA_character_))
  }))
  cbind(postings, pay)
}

# Pay from a UW requisition's detail record: the "Posted Salary Range" flex
# field, kept verbatim as Pay_Text. UW types it by hand, so it can lack the
# "$" ("42,504", "13.00", "10-15") or open with "Up to"; it is read as a
# labeled salary figure either way. With no unit stated, $7-$100 is hourly
# (the same rule as the PeopleAdmin pay fields) and $15,000+ is annual.
parse_uw_posting_pay <- function(json_text) {
  value <- NA_character_
  if (!is.na(json_text)) {
    flex <- jsonlite::fromJSON(json_text)$items$requisitionFlexFields[[1]]
    if (is.data.frame(flex) && all(c("Prompt", "Value") %in% names(flex))) {
      value <- trimws(flex$Value[match("Posted Salary Range", flex$Prompt)])
    }
  }
  if (is.na(value) || !nzchar(value)) return(extract_posted_pay(NA_character_))
  pay <- extract_posted_pay(paste("Salary:", sub("^(up to\\s*)?(\\d)", "\\1$\\2", value, ignore.case = TRUE)))
  if (is.na(pay$Pay_Min)) return(pay)
  if (is.na(pay$Pay_Unit) && pay$Pay_Max >= 7 && pay$Pay_Max <= 100) pay$Pay_Unit <- "hour"
  pay$Pay_Text <- value
  pay
}

parse_uw_requisitions <- function(reqs_df, ui_base) {
  data.frame(
    Title = reqs_df$Title,
    Location = reqs_df$PrimaryLocation,
    Posted_Date = reqs_df$PostedDate,
    Link = paste0(ui_base, "/job/", reqs_df$Id),
    stringsAsFactors = FALSE
  )
}

# ---------------------------------------------------------------------------
# RedRoverK12: fetch_redrover_postings(org_id, org_slug), parse_redrover_json()
# and redrover_org_slug() are in edjobs since 0.14.0 (Montana reads its Red
# Rover boards through the same API). The registry's Platform_Key is the numeric
# organization ID the API takes.
# ---------------------------------------------------------------------------

# The K-12 Posting_Source labels (K12_PLATFORM_SOURCE_LABELS, k12_posting_source_label()) and the mapping of a
# board's fetch to the raw row (k12_raw_rows(), which replaced normalize_id_backed_k12_postings()) are in edjobs
# since 0.114.0 (Utah phase 0 gap 1). WSBA's label stays here.
WSBA_POSTING_SOURCE <- "WSBA statewide vacancies"

# ---------------------------------------------------------------------------
# Applitrack (K-12 districts) -- script-injection endpoint whose payload is
# plain embedded HTML, not real JS execution
# ---------------------------------------------------------------------------

# tenant_path is everything between applitrack.com/ and /onlineapp/ in the
# district's own URL, e.g. "bighorn" for
# https://www.applitrack.com/bighorn/onlineapp/default.aspx. The listing
# markup itself (ul.postingsList, table.title td#wrapword, li span.label/
# span.normal) is unchanged from the original scraper's selectors -- what's
# different is fetching it directly from Output.asp (the endpoint
# default.aspx's own inline script injects via document.write()) instead of
# rendering default.aspx in a browser and waiting for that injection to
# happen.
# Registry Job_Link -> tenant_path: everything between applitrack.com/ and
# /onlineapp/ (shared with drift_check.R, like schoolspring_domain()).
applitrack_tenant_path <- function(job_link) sub(".*applitrack\\.com/([^/]+)/onlineapp.*", "\\1", job_link, ignore.case = TRUE)



# extract_posted_pay() is in edjobs, attached by k12_he_classification.R; standalone scripts
# (repro_scraper.R, live_check_autofix.R) source this file on its own.
if (!exists("extract_posted_pay", mode = "function")) source("k12_he_classification.R")


# ---------------------------------------------------------------------------
# Paylocity Recruiting (Laramie Montessori Charter School, and potentially
# other small orgs found later) -- job list embedded as JSON in the raw
# page, not fetched via a separate API call
# ---------------------------------------------------------------------------

# parse_paylocity_k12_jobs() was parse_paylocity_jobs() until 2026-12-09, when edjobs 0.182.0 added its own
# parse_paylocity_jobs() for the colleges (WyoTech). Kept here under this name: its links and Location differ from
# edjobs's (lowercase "/recruiting/jobs/Details/", the location's name), and the link feeds Laramie Montessori's
# Posting_ID, so moving to edjobs's reader would read as a new posting. Merging the two is open in the ledger.
# company_guid and company_slug come from the org's own recruiting URL:
# https://recruiting.paylocity.com/recruiting/jobs/All/<company_guid>/<company_slug>
fetch_paylocity_jobs <- function(company_guid, company_slug) {
  url <- paste0("https://recruiting.paylocity.com/recruiting/jobs/All/", company_guid, "/", company_slug)
  resp <- request(url) %>% perform_with_retry()
  parse_paylocity_k12_jobs(resp_body_string(resp))
}

parse_paylocity_k12_jobs <- function(html_text) {
  m <- regmatches(html_text, regexpr("window\\.pageData\\s*=\\s*\\{", html_text))
  if (length(m) == 0) {
    return(data.frame(Title = character(0), Location = character(0),
                       Posted_Date = character(0), Link = character(0),
                       stringsAsFactors = FALSE))
  }

  # Brace-counting to find the end of the embedded JSON object, since it's
  # not on its own line and may itself contain nested braces.
  start <- regexpr("window\\.pageData\\s*=\\s*", html_text)
  json_start <- start + attr(start, "match.length")
  remainder <- substring(html_text, json_start)
  depth <- 0
  end_pos <- NA_integer_
  for (i in seq_len(nchar(remainder))) {
    ch <- substr(remainder, i, i)
    if (ch == "{") depth <- depth + 1
    else if (ch == "}") {
      depth <- depth - 1
      if (depth == 0) { end_pos <- i; break }
    }
  }
  if (is.na(end_pos)) {
    return(data.frame(Title = character(0), Location = character(0),
                       Posted_Date = character(0), Link = character(0),
                       stringsAsFactors = FALSE))
  }

  page_data <- jsonlite::fromJSON(substr(remainder, 1, end_pos), simplifyVector = TRUE)
  jobs <- page_data$Jobs

  if (is.null(jobs) || length(jobs) == 0 || nrow(jobs) == 0) {
    return(data.frame(Title = character(0), Location = character(0),
                       Posted_Date = character(0), Link = character(0),
                       stringsAsFactors = FALSE))
  }

  data.frame(
    Title = jobs$JobTitle,
    Location = jobs$LocationName,
    Posted_Date = substr(jobs$PublishedDate, 1, 10),
    Link = paste0("https://recruiting.paylocity.com/recruiting/jobs/Details/", jobs$JobId),
    stringsAsFactors = FALSE
  )
}
