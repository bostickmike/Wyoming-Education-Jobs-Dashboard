# misc_district_scrapers.R is sourced directly (not an R package), so
# testthat::local_mocked_bindings() -- which requires pkgload/a dev
# package -- doesn't work here. mock_globals() is a small dependency-free
# stand-in: temporarily reassigns named functions in the global
# environment (where source()'d functions live) and restores the
# originals via testthat's own teardown hook, same lifecycle
# local_mocked_bindings() would give inside a package.
mock_globals <- function(bindings) {
  # Package functions (edjobs's family routines) aren't in the global
  # environment: a stand-in there masks them, and is removed afterwards.
  had <- vapply(names(bindings), exists, logical(1), envir = globalenv(), inherits = FALSE)
  originals <- mget(names(bindings)[had], envir = globalenv())
  for (name in names(bindings)) assign(name, bindings[[name]], envir = globalenv())
  withr::defer({
    for (name in names(originals)) assign(name, originals[[name]], envir = globalenv())
    rm(list = names(bindings)[!had], envir = globalenv())
  }, envir = parent.frame())
}

# safe_scrape() logs to ./scrape_log.csv: run in a temp folder holding the registry, so the log stays out of
# tests/testthat (it gathered 28 mocked rows a suite run there, 2026-08-02 to 12-04).
fetch_in_tempdir <- function(env = parent.frame()) {
  dir <- withr::local_tempdir(.local_envir = env)
  file.copy(test_path("..", "..", "k12_district_registry.csv"), dir)
  withr::with_dir(dir, fetch_all_misc_district_postings())
}

test_that("misc_district_registry has exactly the 11 read districts/schools, each with a known platform", {
  # 10 real districts + 3 charter schools (Cheyenne Classical Academy and
  # Wyoming Classical Academy on the Educational Networks CMS, Prairie
  # View Community School on its own bespoke platform -- all found
  # 2026-08-06) -- see the registry's own comment for why standalone
  # schools belong here too, not just LEAs.
  # Since 2026-11-16 they are k12_district_registry.csv's district-site rows. Since 2026-12-14 the two classical
  # academies are RobotsTxt (their sites' robots.txt disallows crawlers): 11 read.
  expect_equal(nrow(misc_district_registry), 11)
  expect_false(any(c("Cheyenne Classical Academy", "Wyoming Classical Academy") %in% misc_district_registry$District))
  expect_true(all(misc_district_registry$Platform %in% MISC_DISTRICT_PLATFORMS))
  expect_true(all(c("Job_Link", "List_Start", "List_Stop", "List_Skip") %in% names(misc_district_registry)))
  expect_equal(length(unique(misc_district_registry$District)), 11)
})

test_that("misc_district_coverage_tiers labels the 10 registry districts and WSBA-only orgs distinctly", {
  tiers <- misc_district_coverage_tiers()
  robots <- c("Cheyenne Classical Academy", "Wyoming Classical Academy")
  expect_equal(nrow(tiers), nrow(misc_district_registry) + length(WSBA_ONLY_ORGS) + length(robots))
  expect_true(all(tiers$Data_Coverage[tiers$District %in% robots] == edjobs::ROBOTS_COVERAGE))
  expect_true(all(misc_district_registry$District %in% tiers$District[tiers$Data_Coverage == "Partial (WSBA + own page)"]))
  expect_true(all(WSBA_ONLY_ORGS %in% tiers$District[tiers$Data_Coverage == "Partial (WSBA only)"]))
  # No district should be double-classified.
  expect_equal(length(unique(tiers$District)), nrow(tiers))
})

test_that("the district sites' stage calls each registry row's reader with its list rules", {
  # Since 2026-11-24 the sites are read by edjobs's scrape_registry_platforms(), each row through its scraper_spec().
  expect_equal(misc_district_rows()$District, misc_district_registry$District)
  expect_equal(misc_district_registry$Platform[misc_district_registry$District == "Uinta County School District 4"], "EdlioTabs")
  edlio <- resolve_scraper_call("Weston County School District 1")
  expect_equal(edlio$fn, "fetch_edlio_postings")
  expect_true(all(c("^Open Positions$", "Student Teaching Opportunities") %in% unlist(edlio$args)))
  expect_equal(resolve_scraper_call("Uinta County School District 4")$fn, "fetch_wy_edlio_postings")
  apptegy <- resolve_scraper_call("Weston County School District 7")
  expect_equal(apptegy$fn, "fetch_apptegy_postings")
  expect_true(any(grepl("Subs Needed", unlist(apptegy$args))))
})

test_that("a district site on a platform with no scraper spec stops the stage", {
  rows <- misc_district_rows()[1, , drop = FALSE]
  rows$Platform <- "not-a-real-platform"
  expect_error(scrape_registry_platforms(rows, NULL, source = "k12_district_registry.csv", shape = "raw"), "no scraper spec")
})

test_that("fetch_all_misc_district_postings combines WSBA and district-own postings, deduplicated, with no chromote available", {
  # No chromote_session_factory passed -> each browser read gets a NULL session ->
  # fetch_apptegy_postings(NULL, ...)/fetch_wy_googlesites_postings(NULL, url)
  # are called for the 3 Apptegy districts and Uinta County SD6 and
  # (mocked here) return a fixed result regardless of the NULL session,
  # standing in for what a real browser fetch would return.
  mock_globals(list(
    fetch_wsba_vacancies = function(url) data.frame(
      Title = c("K-6 Elementary Teacher", "K-12 Band Teacher", "Middle School Math Teacher", "Science Teacher"),
      District = c("Niobrara County School District 1", "Niobrara County School District 1",
                   "Snowy Range Academy", "Laramie County School District 1"),
      Location = c("Lusk", "Lusk", "Laramie", "Cheyenne"),
      Posted_Date = c("2026-05-18", "2026-05-11", "2026-05-20", "2026-05-22"),
      Url = c("https://example.com/1", "https://example.com/2", "https://example.com/3", "https://example.com/4"),
      stringsAsFactors = FALSE
    ),
    fetch_smartsites_postings = function(url, location) data.frame(Title = character(0), Location = character(0), Posted_Date = character(0), Link = character(0)),
    fetch_schoolblocks_postings = function(url) data.frame(Title = character(0), Location = character(0), Posted_Date = character(0), Link = character(0)),
    fetch_wy_edlio_postings = function(url) data.frame(Title = character(0), Location = character(0), Posted_Date = character(0), Link = character(0)),
    fetch_edlio_postings = function(url, location, start, stop, skip) data.frame(Title = character(0), Location = character(0), Posted_Date = character(0), Link = character(0)),
    fetch_wy_googlesites_postings = function(session, url) data.frame(Title = character(0), Location = character(0), Posted_Date = character(0), Link = character(0)),
    fetch_educational_networks_postings = function(url) data.frame(Title = character(0), Location = character(0), Posted_Date = character(0), Link = character(0)),
    fetch_prairieview_postings = function(session, url) data.frame(Title = character(0), Location = character(0), Posted_Date = character(0), Link = character(0)),
    fetch_apptegy_postings = function(session, url, location, mode, start, stop, skip) data.frame(
      Title = c("K-6 Elementary Teacher", "SPED Paraprofessional"),  # first is a WSBA duplicate, second is new
      Location = NA_character_, Posted_Date = NA_character_, Link = NA_character_,
      Pay_Min = c(40000, 18.5), Pay_Max = c(45000, 20), Pay_Unit = c("year", "hour"), Pay_Text = c("a", "b")
    )
  ))

  result <- fetch_in_tempdir()

  niobrara <- result[result$District == "Niobrara County School District 1", ]
  # 2 from WSBA + 1 from Apptegy after dedup (the WSBA-duplicate title
  # "K-6 Elementary Teacher" must NOT appear twice).
  expect_equal(nrow(niobrara), 3)
  expect_equal(sum(niobrara$title == "K-6 Elementary Teacher"), 1)
  # WSBA's town goes with its rows; the district's own page gives none (2026-11-26).
  expect_equal(sort(niobrara$location[niobrara$Posting_Source == WSBA_POSTING_SOURCE]), c("Lusk", "Lusk"))
  expect_true(is.na(niobrara$location[niobrara$title == "SPED Paraprofessional"]))
  expect_true("SPED Paraprofessional" %in% niobrara$title)

  # Regression: Snowy Range Academy is a WSBA_ONLY_ORGS entry, not one of
  # the 12 misc_district_registry districts -- confirms its WSBA row
  # actually makes it into the result now, instead of being silently
  # dropped (see WSBA_ONLY_ORGS's comment for the history here).
  snowy_range <- result[result$District == "Snowy Range Academy", ]
  expect_equal(nrow(snowy_range), 1)
  expect_equal(snowy_range$title, "Middle School Math Teacher")
  expect_equal(snowy_range$url, "https://example.com/3")

  # WSBA rows for direct-platform districts must also be forwarded; the
  # final K-12 merge reconciles true overlaps with those direct feeds.
  laramie_1 <- result[result$District == "Laramie County School District 1", ]
  expect_equal(nrow(laramie_1), 1)
  expect_equal(laramie_1$title, "Science Teacher")
  expect_equal(laramie_1$url, "https://example.com/4")

  expect_equal(names(result), c("title", "date_posted", "position", "location", "url", "District", "Posting_Source",
                                "Pay_Min", "Pay_Max", "Pay_Unit", "Pay_Text"))
  expect_true(all(is.na(result$position)))
  # The pay an own page states goes with its row (dropped until 2026-11-25); WSBA's feed gives none.
  para <- niobrara[niobrara$title == "SPED Paraprofessional", ]
  expect_equal(list(para$Pay_Min, para$Pay_Max, para$Pay_Unit), list(18.5, 20, "hour"))
  expect_true(all(is.na(result$Pay_Min[result$Posting_Source == WSBA_POSTING_SOURCE])))
  # Every row says where it was read: WSBA's rows the feed, the district's own page its platform.
  expect_equal(niobrara$Posting_Source[niobrara$title == "SPED Paraprofessional"], "Apptegy district site (direct board)")
  expect_equal(unique(niobrara$Posting_Source[niobrara$title != "SPED Paraprofessional"]), WSBA_POSTING_SOURCE)
  expect_equal(c(snowy_range$Posting_Source, laramie_1$Posting_Source), rep(WSBA_POSTING_SOURCE, 2))
})

test_that("fetch_all_misc_district_postings returns the right empty schema when every source is empty", {
  mock_globals(list(
    fetch_wsba_vacancies = function(url) data.frame(Title = character(0), District = character(0), Location = character(0), Posted_Date = character(0), Url = character(0)),
    fetch_smartsites_postings = function(url, location) data.frame(Title = character(0), Location = character(0), Posted_Date = character(0), Link = character(0)),
    fetch_schoolblocks_postings = function(url) data.frame(Title = character(0), Location = character(0), Posted_Date = character(0), Link = character(0)),
    fetch_wy_edlio_postings = function(url) data.frame(Title = character(0), Location = character(0), Posted_Date = character(0), Link = character(0)),
    fetch_edlio_postings = function(url, location, start, stop, skip) data.frame(Title = character(0), Location = character(0), Posted_Date = character(0), Link = character(0)),
    fetch_wy_googlesites_postings = function(session, url) data.frame(Title = character(0), Location = character(0), Posted_Date = character(0), Link = character(0)),
    fetch_educational_networks_postings = function(url) data.frame(Title = character(0), Location = character(0), Posted_Date = character(0), Link = character(0)),
    fetch_prairieview_postings = function(session, url) data.frame(Title = character(0), Location = character(0), Posted_Date = character(0), Link = character(0)),
    fetch_apptegy_postings = function(session, url, location, mode, start, stop, skip) data.frame(Title = character(0), Location = character(0), Posted_Date = character(0), Link = character(0))
  ))

  result <- fetch_in_tempdir()
  expect_equal(nrow(result), 0)
  expect_equal(names(result), c("title", "date_posted", "position", "location", "url", "District", "Posting_Source",
                                "Pay_Min", "Pay_Max", "Pay_Unit", "Pay_Text"))
})

test_that("remove_wsba_direct_duplicates removes only exact district/title/date overlaps", {
  wsba <- data.frame(
    title = c("Science Teacher", "Science Teacher", "Science Teacher", "Math Teacher"),
    date_posted = as.Date(c("2026-05-22", "2026-05-23", "2026-05-22", NA)),
    District = c(
      "Laramie County School District No. 1",
      "Laramie County School District 1",
      "Natrona School District 1",
      "Laramie County School District 1"
    ),
    stringsAsFactors = FALSE
  )
  direct <- data.frame(
    title = "SCIENCE teacher",
    date_posted = as.Date("2026-05-22"),
    District = "Laramie County School District 1",
    stringsAsFactors = FALSE
  )

  result <- remove_wsba_direct_duplicates(wsba, direct)

  expect_equal(nrow(result), 3)
  expect_equal(as.character(result$date_posted), c("2026-05-23", "2026-05-22", NA))
})

test_that("a WSBA row linking a job ID the district board lists is a duplicate, whatever its wording or date", {
  # Park #6, 2026-11-05: WSBA's title and date differ from the board's.
  wsba <- data.frame(
    title = c("Middle School ASD Special Education Teacher", "Elementary Rural Teacher", "Bus Driver"),
    date_posted = c("2026-03-27", "2026-09-30", "2026-10-01"),
    District = "Park County School District 6",
    url = c("https://www.applitrack.com/park6/OnlineApp/JobPostings/View.asp?AppliTrackJobId=1026",
            "https://www.applitrack.com/park6/OnlineApp/JobPostings/View.asp?AppliTrackJobId=1077",
            "https://www.wsba-wy.org/vacancies"),
    stringsAsFactors = FALSE
  )
  direct <- data.frame(
    title = "ASD Special Education Teacher", date_posted = "2025-12-01", District = "Park County School District 6",
    url = "https://www.applitrack.com/park6/onlineapp/default.aspx?AppliTrackLayoutMode=detail&AppliTrackJobId=1026",
    posting_id = "applitrack:park6:1026", stringsAsFactors = FALSE
  )
  result <- remove_wsba_direct_duplicates(wsba, direct)
  expect_equal(result$title, c("Elementary Rural Teacher", "Bus Driver"))
})

test_that("direct_also_on_wsba flags the direct postings WSBA also lists, by key or by job ID", {
  wsba <- data.frame(
    title = c("Middle School ASD Special Education Teacher", "Science Teacher", "Bus Driver"),
    date_posted = c("2026-03-27", "2026-05-22", "2026-10-01"),
    District = c("Park County School District 6", "Laramie County School District 1", "Park County School District 6"),
    url = c("https://www.applitrack.com/park6/OnlineApp/JobPostings/View.asp?AppliTrackJobId=1026",
            "https://www.wsba-wy.org/vacancies", "https://www.wsba-wy.org/vacancies"),
    stringsAsFactors = FALSE)
  direct <- data.frame(
    title = c("ASD Special Education Teacher", "SCIENCE teacher", "Custodian"),
    date_posted = c("2025-12-01", "2026-05-22", "2026-10-01"),
    District = c("Park County School District 6", "Laramie County School District 1", "Park County School District 6"),
    url = c("https://www.applitrack.com/park6/onlineapp/default.aspx?AppliTrackLayoutMode=detail&AppliTrackJobId=1026",
            "https://laramie1.schoolspring.com/jobs/1", "https://www.applitrack.com/park6/onlineapp/default.aspx?AppliTrackLayoutMode=detail&AppliTrackJobId=2000"),
    posting_id = c("applitrack:park6:1026", NA, "applitrack:park6:2000"), stringsAsFactors = FALSE)
  # job ID match, district/title/date match, no match
  expect_equal(direct_also_on_wsba(direct, wsba), c(TRUE, TRUE, FALSE))
  # The same rows WSBA's own dedup drops: one WSBA row per flagged direct posting here.
  expect_equal(nrow(wsba) - nrow(remove_wsba_direct_duplicates(wsba, direct)), sum(direct_also_on_wsba(direct, wsba)))
  expect_equal(direct_also_on_wsba(direct, wsba[0, ]), c(FALSE, FALSE, FALSE))
  expect_equal(direct_also_on_wsba(direct[0, ], wsba), logical(0))
})

test_that("every registry and misc platform has a Posting_Source label, and WSBA's is the feed label", {
  k12 <- read.csv(here::here("k12_district_registry.csv"), stringsAsFactors = FALSE)
  expect_false(anyNA(k12_posting_source_label(unique(k12$Platform))))
  expect_false(anyNA(k12_posting_source_label(unique(misc_district_registry$Platform))))
  expect_warning(lab <- k12_posting_source_label(c("AppliTrack", "NoSuchPlatform")), "No Posting_Source label")
  expect_equal(lab, c("AppliTrack (direct district board)", "NoSuchPlatform (direct board)"))
  expect_equal(WSBA_POSTING_SOURCE, edjobs::current_state_config()$feed$label)
  expect_equal(WSBA_FEED_LABEL, WSBA_POSTING_SOURCE)
  expect_equal(WSBA_FEED_URL, edjobs::current_state_config()$feed$url)
  # The backfill writes the same wording the scrape does.
  expect_true(all(c(K12_ID_PREFIX_SOURCES, K12_LINK_HOST_SOURCES) %in% K12_PLATFORM_SOURCE_LABELS))
})

test_that("remove_wsba_direct_duplicates provides full central safety net fallback when direct scraper is empty", {
  wsba <- data.frame(
    title = c("Elementary Teacher", "Substitute Teacher"),
    date_posted = as.Date(c("2026-10-28", "2026-10-29")),
    District = c("Fremont County School District 24", "Fremont County School District 24"),
    stringsAsFactors = FALSE
  )
  # Direct scraper errored or returned 0 rows for Fremont 24
  direct <- data.frame(
    title = "Math Teacher",
    date_posted = as.Date("2026-10-28"),
    District = "Natrona School District 1",
    stringsAsFactors = FALSE
  )

  result <- remove_wsba_direct_duplicates(wsba, direct)

  expect_equal(nrow(result), 2)
  expect_equal(result$District, c("Fremont County School District 24", "Fremont County School District 24"))
  expect_equal(result$title, c("Elementary Teacher", "Substitute Teacher"))
})

test_that("generate_wsba_discrepancy_report categorizes ghosts, unmatched jobs, and non-district rows", {
  wsba <- data.frame(
    title = c(
      "Science Teacher",                  # Duplicate of direct (should NOT appear in report)
      "Warehouse Specialist",             # Unmatched, recent (<60d) for Laramie 1
      "Elementary Teacher",               # Unmatched, stale (>60d) for Laramie 1 (ghost job)
      "Undated Role",                     # Unmatched, no date for Laramie 1
      "Speech Pathologist"                # Unmatched, but STRIDE has no direct scraper (ignore)
    ),
    date_posted = c(
      as.character(Sys.Date() - 5),
      as.character(Sys.Date() - 10),
      as.character(Sys.Date() - 120),
      NA,
      as.character(Sys.Date() - 5)
    ),
    location = c("Cheyenne", "Cheyenne", "Cheyenne", "Cheyenne", "Cheyenne"),
    url = c("https://wsba-wy.org/1", "https://wsba-wy.org/2", "https://wsba-wy.org/3", "https://wsba-wy.org/4", "https://wsba-wy.org/5"),
    District = c(
      "Laramie County School District 1",
      "Laramie County School District No. 1",
      "Laramie County School District 1",
      "Laramie County School District 1",
      "STRIDE Learning Center"
    ),
    stringsAsFactors = FALSE
  )

  direct <- data.frame(
    title = "SCIENCE teacher",
    date_posted = as.character(Sys.Date() - 5),
    District = "Laramie County School District 1",
    stringsAsFactors = FALSE
  )

  report <- generate_wsba_discrepancy_report(wsba, direct)

  expect_equal(nrow(report), 3)
  expect_equal(report$Title, c("Warehouse Specialist", "Elementary Teacher", "Undated Role"))
  expect_equal(unique(report$District), "Laramie County School District 1")
  expect_equal(unique(report$Source), "WSBA")
  expect_true(grepl("investigate ATS drift", report$Discrepancy_Type[1]))
  expect_true(grepl("Potential ghost posting on WSBA", report$Discrepancy_Type[2]))
  expect_equal(report$Discrepancy_Type[3], "Unmatched on direct scraper (no date)")
  expect_equal(report$Detected_Date[1], as.character(Sys.Date()))

  # Verify report_path writes out the file during deduplication
  tmp <- tempfile(fileext = ".csv")
  deduped <- remove_wsba_direct_duplicates(wsba, direct, report_path = tmp)
  expect_true(file.exists(tmp))
  read_back <- read.csv(tmp, stringsAsFactors = FALSE)
  expect_equal(nrow(read_back), 3)
  expect_equal(nrow(deduped), 4) # 1 duplicate dropped, 4 survived (including STRIDE)
  unlink(tmp)
})

test_that("wy_salarymap2_rows takes the map's fixed columns from the registries, nothing else (edjobs 0.122.0)", {
  # The committed salarymap2: every other column is left as it is.
  sm <- read.csv(here::here("Wy_Ed_Jobs", "salarymap2.csv"), fileEncoding = "UTF-8")
  expect_silent(out <- wy_salarymap2_rows(sm))   # the list and the file match: nothing added or removed
  fixed <- c("NCES_LEAID", "County", "Latitude", "Longitude", "Job_Link")
  expect_equal(out$District, sm$District)
  expect_equal(out[, setdiff(names(sm), fixed)], sm[, setdiff(names(sm), fixed)])
  listed <- rbind(read_k12_registry()[, c("District", fixed)], read_feed_only_entities()[, c("District", fixed)])
  expect_equal(out$Job_Link, listed$Job_Link[match(out$District, listed$District)])
  expect_true(is.integer(out$NCES_LEAID))
  # Every salarymap2 entity is a scrape target or a WSBA-only org, and the orgs match the feed-only file.
  expect_setequal(sm$District, listed$District)
  expect_equal(WSBA_ONLY_ORGS, read_feed_only_entities()$District)
})

# A district site's posting WSBA also lists counts once (Mike, 2026-11-28). The real pair from the 11-27 archive:
# Laramie Montessori's School Counselor, Paylocity job 4552362, on its Paylocity board and on WSBA (posted dates differ,
# so it matches by the job ID in both links). The Rmd passes the direct-board and district-site rows together.
test_that("a WSBA row that is a district site's posting is dropped, and the site's row keeps Also_On_Feed", {
  a <- read.csv(here::here("Archivek12_Data", "combined_2026-11-27.csv"), colClasses = "character")
  lm <- a[a$District == "Laramie Montessori Charter School", setdiff(names(a), "Also_On_Feed"), drop = FALSE]
  wsba <- lm[wsba_feed_rows(lm), , drop = FALSE]
  site <- lm[!wsba_feed_rows(lm), , drop = FALSE]
  expect_equal(nrow(wsba), 1)
  expect_equal(nrow(site), 2)
  expect_true(all(grepl("^Paylocity", site$Posting_Source)))
  expect_equal(nrow(remove_wsba_direct_duplicates(wsba, site)), 0)
  expect_equal(direct_also_on_wsba(site, wsba), site$title == "School Counselor")
  # Three other WSBA rows that week are district sites' postings worded differently (Park #16's counselor, a near
  # duplicate; Weston #1's girls soccer coach on the same link; Niobrara #1's band teacher on a shared page; all since
  # 2026-12-04); the rest match no district-site row.
  w <- wsba_feed_rows(a)
  sites <- a[!w & !grepl("(direct district board)", a$Posting_Source, fixed = TRUE), , drop = FALSE]
  expect_equal(sum(w) - nrow(remove_wsba_direct_duplicates(a[w, , drop = FALSE], sites)), 4)
  # As the Rmd passes them: the matching columns as text, so a numeric column in one table and text in the other binds.
  direct <- a[grepl("(direct district board)", a$Posting_Source, fixed = TRUE), , drop = FALSE]
  direct$Pay_Min <- suppressWarnings(as.numeric(direct$Pay_Min))
  both <- wsba_match_rows(direct, sites)
  expect_equal(names(both), c("title", "date_posted", "District", "url", "posting_id"))
  expect_equal(nrow(both), nrow(direct) + nrow(sites))
  expect_equal(nrow(remove_wsba_direct_duplicates(wsba, wsba_match_rows(direct, site))), 0)
})

# Near duplicates (edjobs feed_near_duplicate_pairs(), Mike 2026-12-04) on the real 12-02 archive: the WSBA rows the
# exact rule kept, against the board and district-site rows it didn't pair (Also_On_Feed FALSE), stale rows left out.
test_that("a WSBA row worded a little differently from the district's posting is a near duplicate (12-02 archive)", {
  a <- read.csv(here::here("Archivek12_Data", "combined_2026-12-02.csv"), colClasses = "character")
  live <- a[!is_stale_flagged(a$Stale_Reason), , drop = FALSE]
  w <- wsba_feed_rows(live)
  wsba <- live[w, , drop = FALSE]
  board <- live[!w & live$Also_On_Feed != "TRUE", setdiff(names(live), "Also_On_Feed"), drop = FALSE]
  near <- wsba_near_pairs(wsba, board)
  got <- data.frame(District = wsba$District[near$wsba], wsba = wsba$title[near$wsba], board = board$title[near$direct])
  got <- got[order(got$District), ]
  # The third is the same link (edjobs feed_same_link_pairs(), 2026-12-04): Weston #1's district-site row has no date.
  # The fourth is a page several postings share (edjobs feed_shared_page_pairs(), 2026-12-04): Niobrara #1's band
  # teacher, "K-12" set aside.
  expect_equal(got$District, c("Big Horn School District 3", "Niobrara County School District 1",
                               "Park County School District 16", "Weston County School District 1"))
  expect_equal(got$wsba, c("Industrial Arts Teacher", "K-12 Band Teacher", "K-12 School Guidance Counselor",
                           "Head Middle School Girls Soccer Coach"))
  expect_equal(got$board, c("Industrial Arts Education Teacher", "Music/Band Teacher", "School Guidance Counselor",
                            "MS Head Girls Soccer Coach"))
  kept <- remove_wsba_direct_duplicates(wsba, wsba_match_rows(board))
  expect_equal(nrow(wsba) - nrow(kept), 4)
  expect_equal(sum(direct_also_on_wsba(board, wsba)), 4)
  # Exactly those four pair, and all are gone from the kept WSBA rows.
  expect_false(any(c("Industrial Arts Teacher", "K-12 Band Teacher", "K-12 School Guidance Counselor",
                     "Head Middle School Girls Soccer Coach") %in% kept$title))
  # Uinta #4's shared page pairs nothing: its special education teacher stays.
  expect_true("K-12 Special Education Teacher" %in% kept$title)
})

# Stale board ads (edjobs flag_stale_board_postings(), 2026-11-24): flag_stale_k12_rows() on the real 11-20 archive.
# Its Carbon #2 "Occupational Therapist(s)" (AppliTrack job 546, posted 2023-12-22) was also on WSBA (Also_On_Feed);
# that run dropped the WSBA copy as a duplicate, so it is rebuilt here from the board row's link.
test_that("flag_stale_k12_rows flags old board ads and splits off the WSBA copy of one", {
  a <- read.csv(here::here("Archivek12_Data", "combined_2026-11-20.csv"), colClasses = "character")
  wsba_label <- current_state_config()$feed$label
  board <- a$Posting_Source != wsba_label & grepl("direct district board", a$Posting_Source)
  direct <- a[board, setdiff(names(a), "Also_On_Feed"), drop = FALSE]
  other <- a[!board, setdiff(names(a), "Also_On_Feed"), drop = FALSE]
  ot <- direct[direct$posting_id == "applitrack:crb2:546", ]
  expect_equal(nrow(ot), 1)
  copy <- data.frame(title = "Occupational Therapist", date_posted = NA_character_, url = ot$url, District = ot$District,
                     Posting_Source = wsba_label, stringsAsFactors = FALSE)
  other <- dplyr::bind_rows(other, copy)
  is_wsba <- wsba_feed_rows(other)
  out <- flag_stale_k12_rows(direct, other, is_wsba, as.Date("2026-11-20"))
  expect_equal(sum(is_stale_flagged(out$direct$Stale_Reason)), 6)
  expect_false(any(is_stale_flagged(out$other$Stale_Reason[is_wsba])))   # WSBA rows aren't judged by their dates
  expect_equal(nrow(out$wsba_stale), 1)
  expect_equal(out$wsba_stale$Stale_Reason, STALE_FEED_LINK_REASON)
  expect_equal(nrow(out$wsba_keep), sum(is_wsba) - 1)
  # Without stale board rows nothing is split off.
  none <- flag_stale_k12_rows(direct[0, ], other, is_wsba, as.Date("2026-11-20"))
  expect_equal(nrow(none$wsba_stale), 0)
  expect_equal(nrow(none$wsba_keep), sum(is_wsba))
})

# WSBA rows are WSBA's whatever the district: on 2026-11-24, 32 of the 49 were at
# districts with no direct board (Platte #1, STRIDE, ...), which the Rmd's old
# district rule counted as board rows. The live rule and the rebuild's agree.
test_that("wsba_feed_rows marks every WSBA row, at districts with or without a direct board", {
  a <- read.csv(here::here("Archivek12_Data", "combined_2026-11-24.csv"), colClasses = "character")
  w <- wsba_feed_rows(a)
  expect_equal(sum(w), 49)
  expect_true(all(a$Posting_Source[w] == WSBA_POSTING_SOURCE))
  no_board <- w & !a$District %in% read_direct_board_registry()$District
  expect_equal(sum(no_board), 32)
  expect_true("Platte County School District 1" %in% a$District[no_board])
  # The page link alone marks a row when the label is missing.
  b <- data.frame(url = c(WSBA_VACANCIES_URL, "https://platte1.org/x", NA), Posting_Source = NA_character_)
  expect_equal(wsba_feed_rows(b), c(TRUE, FALSE, FALSE))
  expect_equal(wsba_feed_rows(b[, "url", drop = FALSE]), c(TRUE, FALSE, FALSE))
})
