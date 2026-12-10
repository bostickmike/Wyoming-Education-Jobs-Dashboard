# Wyoming's state configuration for the edjobs package (state_config(), since
# edjobs 0.7.0, phase 4). What package code needs to know about this state, as
# data. Sourced by the pipeline's setup chunk, tests/testthat/helper-setup.R
# and .github/scripts/check_salary_drift.R; set before anything refreshes or
# checks one of WY's own reference tables.
library(edjobs)

# Where a Wyoming source name comes from, and how each is scraped
# (edjobs::resolve_scraper_call(), for the PR live check,
# scripts/repro_scraper.R and the auto-fix issue). Two registries, the same
# schema as Montana's (one registry schema, 2026-11-16):
#   - k12_district_registry.csv: every K-12 scrape target, one row each
#     (District, NCES_LEAID, City, County, Latitude, Longitude, Platform,
#     Platform_Key, Job_Link, List_Start, List_Stop, List_Skip): the direct
#     boards, the district sites (fetch_all_misc_district_postings()) and
#     Laramie Montessori's Paylocity board;
#   - he_institution_registry.csv: every college (Institution, County,
#     Latitude, Longitude, Platform, Feed_URL, Job_Link, Location_Pattern,
#     Location_Label).
# WSBA-only orgs (WSBA_ONLY_ORGS) have no scraper of their own and resolve
# to NULL, as does anything else not listed.
# Both are read with edjobs::read_k12_registry() / read_he_registry() (edjobs 0.113.0; text columns, blanks "",
# NCES_LEAID as 7-digit text), which find the repository-root file from tests/testthat too.

# How each platform is scraped: the platforms edjobs scrapes (AppliTrack,
# SchoolSpring, TedK12, Red Rover, Edlio, Apptegy, NEOGOV ...) come from
# edjobs::default_scraper_specs() (edjobs 0.46.0), reading the registry's
# Platform_Key (AppliTrack's tenant path, SchoolSpring's domain, Red Rover's
# org id), Job_Link, City and list rules; the specs below add Wyoming's own
# scrapers and replace PeopleAdmin's.
# The direct district boards: scraped in Wy_ED_Jobs.Rmd's registry loop.
# BIE (edjobs 0.183.0, Mike 2026-12-10): St. Stephens Indian School, a Bureau of Indian Education school, read from
# BIE's national vacancies page (its town in Platform_Key). Most weeks it has no opening.
WY_DIRECT_BOARD_PLATFORMS <- c("AppliTrack", "TedK12", "SchoolSpring", "RedRoverK12", "BIE")
# The direct-board rows only: what the Rmd's registry loop scrapes, and the
# "registered districts" the drift check's WSBA section counts.
read_direct_board_registry <- function() {
  r <- read_k12_registry()
  r[r$Platform %in% WY_DIRECT_BOARD_PLATFORMS, , drop = FALSE]
}
# District sites (read through scrape_registry_platforms() in fetch_all_misc_district_postings()).
# `session = TRUE`: the fetch_* takes a chromote session first.
# `fixture_prefix`: the fixtures' file-name prefix where it isn't the lower-cased platform.
WY_MISC_SCRAPER_SPECS <- list(
  SchoolBlocks = scraper_spec("fetch_schoolblocks_postings", "Job_Link"),
  EdlioTabs = scraper_spec("fetch_wy_edlio_postings", "Job_Link", fixture_prefix = "edlio"),
  GoogleSitesBespoke = scraper_spec("fetch_wy_googlesites_postings", "Job_Link", session = TRUE,
                                    fixture_prefix = "googlesites"),
  EducationalNetworks = scraper_spec("fetch_educational_networks_postings", "Job_Link",
                                     fixture_prefix = "educational_networks"),
  PrairieViewHeuristic = scraper_spec("fetch_prairieview_postings", "Job_Link", session = TRUE, fixture_prefix = "prairieview")
)
WY_OTHER_K12_SCRAPER_SPECS <- list(
  # Laramie Montessori: edjobs's reader (0.182.0) on the board in Job_Link (the colleges' default spec reads Feed_URL).
  Paylocity = scraper_spec("fetch_paylocity_postings", "Job_Link", parse_fn = "parse_paylocity_jobs")
)
# Colleges. `Job_Link`: the page a person would visit (the drift check's
# corroboration step), not necessarily the endpoint the scraper reads.
# Western was once listed at schooljobs.com/careers/westernwyoming, a real
# but wrong NEOGOV agency that returned a plausible "0 jobs found" page; it is
# on PeopleAdmin. PeopleAdmin: WY keeps its campus names (Location_Label)
# rather than the feed's authors (location_from_author = FALSE).
WY_HE_SCRAPER_SPECS <- list(
  PeopleAdmin = scraper_spec("fetch_peopleadmin_atom", list("Feed_URL", "Location_Label",
                                                            location_from_author = function(row) FALSE)),
  UWHeuristic = scraper_spec("fetch_uw_postings"),
  # Private colleges from 2026-12-09 (Mike: every degree-granting college with a campus in the state): Wyoming Catholic
  # College's own page, by its row of css_board_rules.csv. WyoTech's Paylocity board is edjobs's default spec
  # (0.182.0); its row's Location_Pattern keeps the Laramie jobs (the board also lists field recruiters elsewhere).
  CSSBoard = css_board_spec(css_board_rules, "Feed_URL", "Town", "Institution")
)
# The colleges' pages by name.
he_institution_urls <- local({ he <- read_he_registry(); stats::setNames(he$Job_Link, he$Institution) })
# salarymap.csv's rows and fixed columns from he_institution_registry.csv: edjobs he_salarymap_rows() since 0.120.0
# (refresh_he_context(); the registry is the list, Mike 2026-11-28; this file's refresh_he_static_columns() stopped the
# run when the two lists differed).

# A school's SAIPE population when the Census geocoder failed and last run's file has none (2026-11-19). The
# carried-over Child_Poverty_Basis ("Surrounding district: A / B") names the host district(s); their population comes
# from this run's SAIPE rows (`saipe`: LEAID, Child_Poverty_Rate, SAIPE_Population), pooled the way
# edjobs::surrounding_district_poverty() pools them, so add_saipe_range() can still give the 90% range. NA when the
# basis is missing or names no district in `saipe`. `district_names`: LEAID -> display name.
carried_surrounding_population <- function(basis, saipe, district_names) {
  if (is.na(basis) || !grepl("^Surrounding district: ", basis)) return(NA_real_)
  hosts <- strsplit(sub("^Surrounding district: ", "", basis), " / ", fixed = TRUE)[[1]]
  ids <- unique(c(names(district_names)[district_names %in% hosts], hosts[hosts %in% as.character(saipe$LEAID)]))
  pool_saipe_population(saipe[as.character(saipe$LEAID) %in% ids, , drop = FALSE])
}

# The K-12 board scrape and build settings (edjobs scrape_k12() + build_k12(), gap 3 slices 2 & 4, 2026-11-28):
# one group per direct-board row in registry order (the order the Rmd's loop bound them), each platform's expected
# columns as the loop had them, SchoolSpring's per-posting details after its fetch, and the state's
# feed/identity/combinedclean hooks for build_k12().
wy_k12_feed_step <- function(frames, run_date, registry) {
  direct <- frames$direct
  other <- frames$other
  is_wsba <- wsba_feed_rows(other)
  stale <- flag_stale_k12_rows(direct, other, is_wsba, run_date)
  direct <- stale$direct
  other <- stale$other
  wsba_all <- stale$wsba_keep
  wsba_stale_rows <- stale$wsba_stale
  message(sprintf("Stale board ads: %d of %d board posting(s) flagged, and %d WSBA row(s) that are the same ads (not counted).",
                  sum(is_stale_flagged(direct$Stale_Reason)) + sum(is_stale_flagged(other$Stale_Reason[!is_wsba])),
                  nrow(direct) + sum(!is_wsba), nrow(wsba_stale_rows)))
  utils::write.csv(generate_wsba_discrepancy_report(wsba_all, drop_stale_rows(direct)),
                   "wy_discrepancy_report.csv", row.names = FALSE)
  wsba_rows <- remove_wsba_direct_duplicates(
    wsba_all,
    wsba_match_rows(drop_stale_rows(direct), drop_stale_rows(other[!is_wsba, , drop = FALSE]))
  )
  wsba_checks <- tryCatch(
    check_posting_pages(wsba_rows$url, run_date, session_factory = function() chromote::ChromoteSession$new()),
    error = function(e) { message("WSBA posting checks skipped: ", conditionMessage(e)); NULL })
  if (!is.null(wsba_checks) && nrow(wsba_checks) > 0) {
    n_before <- nrow(wsba_rows)
    wsba_rows <- drop_closed_wsba_rows(wsba_rows, wsba_checks)
    message(sprintf("WSBA posting checks: %d page(s) checked, %d closed WSBA row(s) dropped.",
                    nrow(wsba_checks), n_before - nrow(wsba_rows)))
    k <- match(wsba_checks$Check_URL, posting_status_check_url(other$url))
    wsba_checks$Segment <- "K-12"
    wsba_checks$District <- other$District[k]
    wsba_checks$Title <- other$title[k]
    wsba_checks$Last_Listed <- format(run_date)
  }
  other_rows <- other[!is_wsba, , drop = FALSE]
  direct$Also_On_Feed <- direct_also_on_wsba(direct, other[is_wsba, , drop = FALSE])
  if (nrow(other_rows) > 0) other_rows$Also_On_Feed <- direct_also_on_wsba(other_rows, other[is_wsba, , drop = FALSE])
  if (nrow(wsba_rows) > 0) wsba_rows$Also_On_Feed <- FALSE
  if (nrow(wsba_stale_rows) > 0) wsba_stale_rows$Also_On_Feed <- FALSE
  list(rows = dplyr::bind_rows(direct, other_rows, wsba_rows, wsba_stale_rows),
       extras = list(wsba_checks = wsba_checks))
}
wy_k12_identity <- function(df) {
  df$posting_id <- wy_k12_posting_id(df)
  df
}
wy_k12_combinedclean_step <- function(archived, oews_wages, registry, config) {
  district_county <- utils::read.csv(file.path(config$app_dir, "salarymap2.csv"),
                                     stringsAsFactors = FALSE)[, c("District", "County")]
  # distinct() drops identical rows (Sweetwater SD1's Applitrack "?all=1" lists one opening once per building:
  # 96 rows for 80 openings). It must run here, before classify_k12_position() replaces the raw `position`:
  # older SchoolSpring rows carry the building name there, which keeps 26 "one coach per school" postings apart.
  counted <- archived %>%
    drop_stale_rows() %>%
    dplyr::distinct() %>%
    collapse_duplicate_posting_ids("combinedclean")
  wy_k12_combinedclean(counted, oews_wages, district_county)
}
WY_K12_CONFIG <- k12_config(
  expected_cols = list(AppliTrack = c("title", "position", "position2", "date_posted", "location", "closing_date"),
                       TedK12 = c("title", "date_posted", "position", "location", "url"),
                       SchoolSpring = c("Title", "Location", "Posted_Date", "Posting_ID", "Link"),
                       RedRoverK12 = c("Title", "Location", "Posted_Date", "Posting_ID", "Link")),
  after = list(SchoolSpring = function(df, row) if ("Link" %in% names(df)) add_schoolspring_details(df) else df),
  feed_step = wy_k12_feed_step,
  text_cols = "title",
  fill_locations = TRUE,
  correct_feed_locations = TRUE,
  identity = wy_k12_identity,
  combinedclean = wy_k12_combinedclean_step,
  history_id_col = NULL)

# The college run's settings (edjobs scrape_he() / run_he(), gap 3 slice 1a, 2026-11-28; Mike's option A): one group
# per registry row in file order (the default), the name corrections, and UW's own salary book for its staff
# postings after the IPEDS estimates (uw_salary_book.R: the median salary of UW staff with the same title).
wy_uw_salary_book_step <- function(hedata) {
  path <- file.path("Wy_Ed_Jobs", "uw_salary_book.csv")
  if (!file.exists(path) || !"Est_Pay" %in% names(hedata)) return(hedata)
  attach_uw_salary_book_estimates(hedata, utils::read.csv(path, stringsAsFactors = FALSE))
}
wy_uw_salary_book_refresh <- function() {
  path <- file.path("Wy_Ed_Jobs", "uw_salary_book.csv")
  tryCatch(refresh_uw_salary_book(path), error = function(e) log_reference_result(path, "error", conditionMessage(e)))
}
WY_HE_CONFIG <- he_config(canonicalize = function(x) canonicalize_he_institution(x), after_finish = wy_uw_salary_book_step,
                          refresh_extra = wy_uw_salary_book_refresh)

set_state_config(state_config(
  state = "Wyoming", fips = "56", app_dir = "Wy_Ed_Jobs", he = WY_HE_CONFIG, k12 = WY_K12_CONFIG,
  feed = list(short_name = "WSBA", label = "WSBA statewide vacancies", url = "https://www.wsba-wy.org/vacancies",
              discrepancy_file = "wy_discrepancy_report.csv",
              signature = c("wsba", "wyoming")),   # words the page must show (pre-flight canary, edjobs 0.52.0)
  # How the weekly checks name a K-12 row's source (edjobs 0.51.0): archive district names canonicalized, as
  # combinedclean.csv already is (k12_he_classification.R); the feed section counts the direct boards only.
  k12_source_names = function(df) canonicalize_k12_district(df$District),
  direct_registry = read_direct_board_registry,
  # Districts SAIPE has no child poverty rate for (a BOCES; the state's school at the Boys School), so the Census
  # check (edjobs 0.53.0) expects one for every other district in salarymap2.csv.
  # St. Stephens Indian School (BIE, 2026-12-10) isn't a Wyoming school district, so SAIPE has no row for it either.
  saipe_gaps = c("Northeast Wyoming BOCES", "Wyoming Boys School", "St. Stephens Indian School"),
  # The weekly salary check (edjobs 0.57.0): each source's coverage against last run's committed file (it counted WSBA's
  # rows before, which passed with 10 districts lacking a base salary). Bounds are generous (2025-26 teacher base
  # $45k-$57k, superintendents $127k-$175k): they catch a misread digit, not real variation. The Sheridan/Gillette
  # split watch is ipeds_unitids.R's, sourced by check_salary_drift.R.
  salary_checks = salary_checks(
    coverage = data.frame(
      name = c("K-12 teacher base salary (WSBA)", "K-12 superintendent salary (WSBA)", "K-12 teacher FTE (CCD)",
               "HE avg faculty salary (IPEDS)", "HE fall enrollment FTE (IPEDS)", "HE 5-year enrollment trend (IPEDS)",
               "HE Pell Grant recipient share (FSA)"),
      file = rep(c("salarymap2.csv", "salarymap.csv"), c(3, 4)),
      column = c("Teacher_Base_Salary", "Superintendent_Salary", "Teachers_Total_FTE", "Faculty_Avg_Salary",
                 "Enrollment", "Enrollment_Change_Pct", "Pell_Recipient_Share")),
    bounds = data.frame(
      name = c("K-12 teacher base salary (WSBA)", "K-12 superintendent salary (WSBA)", "HE avg faculty salary (IPEDS)"),
      file = c("salarymap2.csv", "salarymap2.csv", "salarymap.csv"),
      column = c("Teacher_Base_Salary", "Superintendent_Salary", "Faculty_Avg_Salary"),
      min_ok = c(25000, 60000, 30000), max_ok = c(150000, 350000, 150000)),
    yoy = data.frame(file = c("salarymap2.csv", "salarymap.csv"), current = c("Teacher_Base_Salary", "Faculty_Avg_Salary"),
                     prior = c("Teacher_Base_Salary_Prior_Year", "Faculty_Avg_Salary_Y1Ago")),
    extra = function() sheridan_gillette_split_lines()),
  # The drift corroboration's URL lookup (edjobs 0.55.0): registry links are keyed by the raw spelling ("Converse County
  # School Distrcit 2") while the drift check flags the corrected one, so the keys are canonicalized the same way.
  canonical_source_name = function(x) canonicalize_k12_district(x),
  drift_intro = paste("A source is flagged when it has at least 2 weeks of history averaging real postings, and this week's count dropped to 20% or less of that average.",
                      "This is the same failure signature that hid ~200 real postings across 10 Applitrack districts on 2026-08-03 (a Windows-1252 encoding bug, not real absence of jobs) -- these entries are corroborated against the actual live page but still need a human look."),
  # The first archive that counts toward the drift check's per-source
  # baselines: earlier runs predate fixes that changed the counts.
  drift_baseline_from = "2026-08-03",
  # The boards' own time zone: the day a presence check counts for, a JSON-LD date's local day (edjobs 0.44.0).
  timezone = "America/Denver",
  scraper_sources = list(
    # The registry sits at the repository root; tests run from tests/testthat.
    scraper_registry(read_k12_registry, "District", "k12_district_registry.csv",
                     specs = scraper_specs(c(WY_MISC_SCRAPER_SPECS, WY_OTHER_K12_SCRAPER_SPECS))),
    scraper_registry(read_he_registry, "Institution", "he_institution_registry.csv",
                     specs = scraper_specs(WY_HE_SCRAPER_SPECS))
  ),
  # The auto-fix issue: scraper files read as text; fixtures are named
  # <platform>_<district>..., and several districts share one parser.
  autofix = list(scraper_files = c("direct_api_scrapers.R", "misc_district_scrapers.R"), fixtures_by = "name",
                 fixture_example = "tests/testthat/fixtures/misc_districts/{platform}_<district>_rendered_{date}.txt"),
  # WY's own reference tables (the shared ones are edjobs::REFERENCE_TABLE_RULES).
  reference_tables = list(
    uw_salary_book = list(name = "UW salary book", required = "Salary",
                          bounds = list(Salary = c(1000, 5000000)),
                          year_col = "Fiscal_Year", max_age = 2)
  )
))
