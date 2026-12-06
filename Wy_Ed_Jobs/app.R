library(shiny)
library(bslib)
library(shinyWidgets)
library(tidyverse)
library(DT)
library(data.table)
library(leaflet)
library(plotly)
library(scales)
library(stringr)
library(readxl)
library(shinycssloaders)
# Shared helpers (pay and date text, sparklines, trends, job search, first-seen fill): bostickmike/edjobs at the
# version in ../EDJOBS_VERSION (package phase 6, 2026-11-16). The deploy manifest records it as a GitHub package.
library(edjobs)
FEEDBACK_REPO_DEFAULT <- "bostickmike/Wyoming-Education-Jobs-Dashboard"
# Listing Duration tabs: FALSE shows the table only (as since 11-14). TRUE shows the Kaplan-Meier medians, charts and
# table from listing_durations_*.csv (edjobs 0.163.0). Turn on only after the agreed checks pass (Mike 12-03; ledger,
# "What the paused Listing Duration tabs show").
LISTING_DURATIONS_LIVE <- FALSE

#--------------------------------------------------
# Schema guard -- if a pipeline chunk ever silently drops or renames a
# column app.R references by name, the failure mode used to be a bare
# "object 'Teachers_Total_FTE' not found" crash for the first user who
# opened the dashboard after a bad deploy, with nothing identifying which
# upstream FILE was actually responsible. The real prevention lives in
# schema_check.R + .github/scripts/verify_schema.R at the repo root, which
# blocks a schema-broken commit from ever reaching this deployed app in the
# first place -- but this app folder is deployed standalone (Connect Cloud
# only bundles Wy_Ed_Jobs/, not the repo root), so it can't source that
# file directly. validate_and_pad_schema() is the deployed app's own last
# line of defense: any dataset actually missing an expected column gets
# that column backfilled with NA (so downstream mutate/select references
# don't hard-crash the whole app for every feature) and the problem is
# recorded in DATA_LOAD_ISSUES for a visible Home-tab banner instead of a
# silent blank field or an opaque stack trace.
#--------------------------------------------------
DATA_LOAD_ISSUES <- character(0)
# validate_and_pad_schema() (edjobs) reports a file's missing columns through this.
note_load_issue <- function(msg) DATA_LOAD_ISSUES <<- c(DATA_LOAD_ISSUES, msg)

# Where the data files are read from (edjobs 0.174.0): the set the weekly run published on the repo's `data` branch,
# downloaded when the app starts, else this app's bundled copy, whole (published_app_dir(); the footer then says
# which date it shows). Every data file below is read through data_file().
DATA_DIR <- published_app_dir("bostickmike/Wyoming-Education-Jobs-Dashboard")
data_file <- function(f) file.path(DATA_DIR, f)

# The tables every state reads the same way (edjobs read_dashboard_tables(), 0.156.0): first_seen_table,
# qcew_school_pay, the weekly and job-type totals, data_dictionary, he_job_duration_spells, henowsum_he,
# he_history, k12_recent / he_recent, he_new_this_week, he_faculty_current_counts and source_dates.
list2env(read_dashboard_tables(app_dir = DATA_DIR, on_missing = note_load_issue), environment())


POSTED_LISTED_NOTE <- paste0(
  "Posted / listed is the date the posting gives. Where the job board gives none, it shows the first week this ",
  "dashboard found the posting (\"First seen\"), or \"On the board since at least\" when the posting was already up ",
  "the first time this dashboard checked that board. \"About <date>\" and \"Before <date>\" are dates worked out from a board ",
  "that says \"Posted 3 weeks ago\" or \"more than 30 days ago\". ")




# Map pay bands. Each posting is compared in its own unit -- an hourly wage
# is never turned into an annual one -- so day rates, stipends and per-credit
# pay appear only under "All".
PAY_BANDS <- list(
  hour_lt18  = list(unit = "hour", lo = 0,     hi = 18,    label = "under $18/hr"),
  hour_18_25 = list(unit = "hour", lo = 18,    hi = 25,    label = "$18\u201325/hr"),
  hour_25p   = list(unit = "hour", lo = 25,    hi = Inf,   label = "$25+/hr"),
  year_lt60  = list(unit = "year", lo = 0,     hi = 60000, label = "under $60k/yr"),
  year_60_70 = list(unit = "year", lo = 60000, hi = 70000, label = "$60\u201370k/yr"),
  year_70p   = list(unit = "year", lo = 70000, hi = Inf,   label = "$70k+/yr")
)


#--------------------------------------------------
# Load K-12 data
#--------------------------------------------------
combineddata <- read.csv(data_file("combinedclean.csv"), fileEncoding = "UTF-8")
# Posted-pay columns are optional (absent from files written before the
# pipeline captured pay) -- padded here rather than in validate_and_pad_schema(),
# which would flag their absence as a schema problem on the Home tab.
# The BLS estimate columns (Est_*) are optional the same way.
for (col in c("Pay_Min", "Pay_Max", "Pay_Unit", "Pay_Text",
              "Est_Pay", "Est_Pay_Unit", "Est_Occupation", "Est_Area", "Est_Year", "Role_Hint", "Archive_Date",
              "Board_Unchanged_Since")) {
  if (!col %in% names(combineddata)) combineddata[[col]] <- NA
}
oews_year <- na.omit(combineddata$Est_Year)[1]
combineddata <- combineddata %>%
  validate_and_pad_schema(c("District", "title", "position", "location", "date_posted", "url", "Posting_ID"), "combinedclean.csv",
                          on_missing = note_load_issue) %>%
  mutate(`Posted Pay` = format_posted_pay(Pay_Min, Pay_Max, Pay_Unit),
         `Typical pay (BLS est.)` = format_bls_estimate(Est_Pay, Est_Pay_Unit, Est_Occupation, Est_Area, !is.na(Pay_Min)),
         # Home page job-type tables: TRUE unless edjobs classify_work_schedule() marks the posting as a substitute,
         # extra duty, part-time, student or temporary job (the same call as the pipeline's
         # k12_jobtype_weekly_totals.csv, so the counts agree; WY has no role hints, so Role_Hint is NA).
         .Not_Marked = is.na(classify_work_schedule(title, k12_position = position, role_hint = Role_Hint)),
         # "Last seen on its board" (edjobs 0.168.0): the daily presence check's key and the run date.
         .Link_Key = k12_link_posting_id(url), .Run_Date = Archive_Date) %>%
  select(District, title, position, location, `Posted Pay`, `Typical pay (BLS est.)`, date_posted, url,
         Posting_ID, Pay_Min, Pay_Max, Pay_Unit, Est_Pay, Est_Pay_Unit, .Not_Marked, .Link_Key, .Run_Date,
         Board_Unchanged_Since) %>%
  mutate(District = str_squish(as.character(District))) %>%
  mutate(date_posted = format_posted_or_listed_date(date_posted)) %>%
  mutate(date_posted = fill_first_seen(date_posted, District, title, url, "K-12", lookup = first_seen_table)) %>%
  # An undated posting on a board whose postings haven't changed in 8+ weeks (edjobs 0.170.0; Mike 12-05, option B).
  mutate(date_posted = note_board_unchanged(date_posted, Board_Unchanged_Since)) %>%
  select(-Board_Unchanged_Since) %>%
  arrange(District, title) %>%
  mutate(url = paste0('<a href="', url, '" target="_blank">', url, '</a>')) %>%
  rename(Title = title, Position = position, Location = location,
         `Posted / listed` = date_posted, Link = url)

mapdata2_k12 <- read.csv(data_file("salarymap2.csv"), fileEncoding = "UTF-8")
# Optional columns (absent before the first run that writes them, 2026-11-09):
# padded here rather than in validate_and_pad_schema(), which would flag their
# absence as a data problem on the Home tab.
# Child_Poverty_Low / _High: Census's approximate 90% range (edjobs 0.27.0, first written by the run after 2026-11-15).
for (col in c("Child_Poverty_Basis", "Free_Reduced_Lunch_Share", "FRL_Year", "Child_Poverty_Low", "Child_Poverty_High",
               "Median_Household_Income_MOE", "Median_Gross_Rent_MOE", "Mining_Employment_Share_MOE")) {
  if (!col %in% names(mapdata2_k12)) mapdata2_k12[[col]] <- NA
}
mapdata2_k12 <- mapdata2_k12 %>%
  validate_and_pad_schema(c("District", "County", "Latitude", "Longitude", "Job_Link",
                             "Teacher_Base_Salary", "Teacher_Base_Salary_Prior_Year", "Salary_Year",
                             "Superintendent_Salary", "Superintendent_Contract_Days", "Salary_Source",
                             "Teachers_Total_FTE", "Data_Coverage", "Enrollment",
                             "Median_Household_Income", "Median_Gross_Rent", "Mining_Employment_Share",
                             "Population_Change_Pct", "ACS_Year", "Child_Poverty_Rate", "SAIPE_Year",
                             "Teacher_Avg_Salary"),
                           "salarymap2.csv", on_missing = note_load_issue) %>%
  rename(Name = District)

# District salary lookup for the Jobs Table
k12_salary_lookup <- mapdata2_k12 %>%
  select(Name, Teacher_Base_Salary, Teacher_Base_Salary_Prior_Year, Teacher_Avg_Salary) %>%
  mutate(
    `District Starting Base` = ifelse(
      is.na(Teacher_Base_Salary),
      "—",
      scales::dollar(Teacher_Base_Salary, accuracy = 1)
    )
  )

# Role-specific WDE salary lookup for K-12 Jobs Table
# Maps job position/title to its specific assignment-category benchmark in WDE602
wde_staff_file <- data_file("wde602_district_staff_salaries.csv")
if (file.exists(wde_staff_file)) {
  wde_staff <- read.csv(wde_staff_file, fileEncoding = "UTF-8", stringsAsFactors = FALSE)
  canonicalize_wde_dist <- function(name) {
    name <- trimws(name)
    m <- regmatches(name, regexec("^(.+?)\\s*#(\\d+)$", name))
    vapply(m, function(parts) {
      if (length(parts) != 3) return(parts[1])
      county <- parts[2]
      num <- parts[3]
      if (county %in% c("Big Horn", "Natrona")) {
        paste0(county, " School District ", num)
      } else {
        paste0(county, " County School District ", num)
      }
    }, character(1))
  }
  wde_staff$canon_district <- canonicalize_wde_dist(wde_staff$District_Name)
  wde_staff$Salary_Num <- suppressWarnings(as.numeric(wde_staff$Average_Total_Salary))

  map_pos_to_wde_group <- function(pos, title) {
    pos_l <- tolower(pos)
    title_l <- tolower(title)
    case_when(
      pos_l %in% c("teacher", "part-time teacher") ~ "SUBTOTAL Instructional Staff Teachers",
      pos_l == "administration" ~ "School Building Administrators",
      pos_l == "paraprofessional" ~ "Instructional Aides",
      pos_l == "transportation" ~ "School Bus Drivers",
      pos_l == "custodial/maintenance" ~ "Operation and Maintenance",
      pos_l == "food services" ~ "Food Service Staff",
      pos_l == "staff" ~ "School Secretary/Clerical Support",
      pos_l == "support services" & grepl("counselor", title_l) ~ "TOTAL Counselors",
      pos_l == "support services" ~ "Student Support Staff -- Professional",
      # Substitutes (daily rate), coaches (stipends), child care and
      # unclassified postings have no WDE602 counterpart -- leave them blank
      # rather than showing the teacher average.
      TRUE ~ NA_character_
    )
  }

  combineddata <- combineddata %>%
    mutate(WDE_Group = map_pos_to_wde_group(Position, Title)) %>%
    left_join(
      wde_staff %>%
        filter(!is.na(canon_district) & !is.na(Salary_Num) & Salary_Num > 0) %>%
        select(canon_district, Group_Name, Salary_Num),
      by = c("District" = "canon_district", "WDE_Group" = "Group_Name")
    ) %>%
    left_join(k12_salary_lookup, by = c("District" = "Name")) %>%
    mutate(
      Role_Suffix = case_when(
        WDE_Group == "School Building Administrators" ~ " (Admin)",
        WDE_Group == "Instructional Aides" ~ " (Aide)",
        WDE_Group == "School Bus Drivers" ~ " (Bus)",
        WDE_Group == "Operation and Maintenance" ~ " (Maint)",
        WDE_Group == "Food Service Staff" ~ " (Food)",
        WDE_Group == "School Secretary/Clerical Support" ~ " (Clerical)",
        WDE_Group == "TOTAL Counselors" ~ " (Counselor)",
        WDE_Group == "Student Support Staff -- Professional" ~ " (Support)",
        TRUE ~ ""
      ),
      is_teacher_row = Position %in% c("Teacher", "Part-Time Teacher"),
      # Only a teacher row may fall back to the district teacher average; any
      # other role without its own WDE602 figure stays blank.
      Final_Salary = ifelse(is_teacher_row, coalesce(Salary_Num, Teacher_Avg_Salary), Salary_Num),
      `Teacher Starting Base` = ifelse(is_teacher_row, `District Starting Base`, "—"),
      `Role Avg Salary` = ifelse(
        is.na(Final_Salary),
        "—",
        paste0(scales::dollar(round(Final_Salary), accuracy = 1), ifelse(is.na(Salary_Num), "", Role_Suffix))
      ),
      # Figure for the map's pay bands: posted pay, else the WDE602 role
      # figure (the district teacher average on a teaching posting), else
      # the BLS estimate.
      .Pay_Value = posting_pay_value(Pay_Min, Pay_Max, Pay_Unit, coalesce(Final_Salary, Est_Pay),
                                     ifelse(!is.na(Final_Salary), "year", Est_Pay_Unit))$value,
      .Pay_Unit = posting_pay_value(Pay_Min, Pay_Max, Pay_Unit, coalesce(Final_Salary, Est_Pay),
                                    ifelse(!is.na(Final_Salary), "year", Est_Pay_Unit))$unit
    ) %>%
    select(District, Title, Position, Location, `Posted Pay`, `Typical pay (BLS est.)`, `Teacher Starting Base`,
           `Role Avg Salary`, `Posted / listed`, Link, Posting_ID, .Pay_Value, .Pay_Unit, .Not_Marked, .Link_Key, .Run_Date)
} else {
  combineddata <- combineddata %>%
    left_join(k12_salary_lookup, by = c("District" = "Name")) %>%
    mutate(
      is_teacher_row = Position %in% c("Teacher", "Part-Time Teacher"),
      `Role Avg Salary` = ifelse(
        !is_teacher_row | is.na(Teacher_Avg_Salary),
        "—",
        scales::dollar(Teacher_Avg_Salary, accuracy = 1)
      ),
      `Teacher Starting Base` = ifelse(is_teacher_row, `District Starting Base`, "—"),
      .fallback_value = ifelse(is_teacher_row & !is.na(Teacher_Avg_Salary), Teacher_Avg_Salary, Est_Pay),
      .fallback_unit = ifelse(is_teacher_row & !is.na(Teacher_Avg_Salary), "year", Est_Pay_Unit),
      .Pay_Value = posting_pay_value(Pay_Min, Pay_Max, Pay_Unit, .fallback_value, .fallback_unit)$value,
      .Pay_Unit = posting_pay_value(Pay_Min, Pay_Max, Pay_Unit, .fallback_value, .fallback_unit)$unit
    ) %>%
    select(District, Title, Position, Location, `Posted Pay`, `Typical pay (BLS est.)`, `Teacher Starting Base`,
           `Role Avg Salary`, `Posted / listed`, Link, Posting_ID, .Pay_Value, .Pay_Unit, .Not_Marked, .Link_Key, .Run_Date)
}

# Weekly ALL-category posting totals per district/institution (not scoped
# to Teacher/Faculty like k12_history/he_history below) -- powers the
# sparkline trend next to each entity's raw count on the Top Hiring
# tables, matching that same all-category count rather than a
# teacher/faculty-only proxy that wouldn't line up with the number shown.
# Twice-weekly runs (2026-11-17): every history file the charts read is rolled up to each ISO week's last run
# (latest_snapshot_per_week()), so a chart has one point a week and "new this week" compares with a week ago.
# k12_district_weekly_totals, job_duration_spells, k12nowsum, k12_history and k12_teacher_current_counts: edjobs
# k12_history_tables() (0.158.0).
list2env(k12_history_tables(app_dir = DATA_DIR, on_missing = note_load_issue), environment())




k12sum <- read.csv(data_file("allsum.csv"), fileEncoding = "UTF-8") %>%
  validate_and_pad_schema(c("Broad_Category", "Archive_Date", "District", "sum"), "allsum.csv", on_missing = note_load_issue) %>%
  mutate(District = str_squish(as.character(District)),
         Broad_Category = dplyr::recode(Broad_Category,
                                        "English Language Arts Secondary" = "Engl. LA",
                                        "Secondary Social Studies" = "Soc. St.",
                                        "Special Education - General" = "SpEd - General",
                                        "Special Education - Resource/Life Skills" = "SpEd - Resource/LS",
                                        "CTE - Trades, Ag & Technical" = "CTE - Trades/Ag",
                                        "CTE - Business & Family Sciences" = "CTE - Biz/Family")) %>%
  filter(Broad_Category != "Other")

k12sum$Archive_Date <- as.Date(k12sum$Archive_Date)
k12sum <- latest_snapshot_per_week(k12sum)

# The source aggregation (group_by + summarize) only produces a row for a
# Broad_Category/Archive_Date/District combination that actually had at
# least one posting -- a week with zero postings for a category is simply
# absent, not an explicit 0. geom_line() then draws straight through that
# gap, silently connecting the surrounding weeks and making it look like
# the count never dropped. tidyr::complete() fills every combination that
# doesn't exist with a real 0 so the line actually dips.
k12sum <- k12sum %>%
  tidyr::complete(Broad_Category, Archive_Date, District, fill = list(sum = 0))



#--------------------------------------------------
# Load Higher Ed data
#--------------------------------------------------
# The college Jobs table: edjobs he_jobs_table() (0.158.0; column types from every row of hedata.xlsx).
ccdata <- he_jobs_table(app_dir = DATA_DIR, first_seen_table = first_seen_table, on_missing = note_load_issue)
he_faculty_counts <- summarize_he_faculty_postings(ccdata$Title)

mapdata2_he <- read.csv(data_file("salarymap.csv"))
# ACS margins of error (edjobs 0.28.0): optional until the first run writes them.
for (col in c("Median_Household_Income_MOE", "Median_Gross_Rent_MOE", "Mining_Employment_Share_MOE")) if (!col %in% names(mapdata2_he)) mapdata2_he[[col]] <- NA_real_
mapdata2_he <- mapdata2_he %>%
  validate_and_pad_schema(c("Name", "Longitude", "Latitude", "Link", "Faculty_Avg_Salary",
                             "Faculty_Avg_Salary_Professor", "Faculty_Count", "Salary_Year",
                             "Salary_Note", "Salary_Source", "Faculty_Avg_Salary_Y1Ago", "Faculty_Avg_Salary_Y2Ago",
                             "County", "Median_Household_Income", "Median_Gross_Rent",
                             "Mining_Employment_Share", "Population_Change_Pct", "ACS_Year",
                             "Enrollment", "Enrollment_Change_Pct", "Pell_Recipient_Share", "Pell_Year"),
                           "salarymap.csv", on_missing = note_load_issue) %>%
  mutate(Salary_Year = as.character(Salary_Year), Pell_Year = as.character(Pell_Year))

# Institution faculty salary lookup for the Higher Ed Jobs Table
he_salary_lookup <- he_salary_lookup_table(mapdata2_he)

list2env(place_he_campuses(ccdata), environment())  # .Map_Name, he_campus_points, he_unplaced_n (edjobs 0.157.0)
# Postings shown at the main campus because they name no town in the state
# (a department or building, several sites, "United States", another state).
he_place_note <- if (any(!is.na(ccdata$Place_Basis))) paste0(
  "College postings are shown at the town the posting names (a branch campus, outreach center or field office). ",
  format(he_unplaced_n, big.mark = ","), " of ", format(nrow(ccdata), big.mark = ","),
  " current college postings don't name one Wyoming town (the job board gives a department, a building or no place, ",
  "or the job covers several sites or is out of state) and are shown at the institution's main campus.") else ""

ccdata <- ccdata %>%
  left_join(he_salary_lookup, by = c("Institution" = "Name")) %>%
  # Figure for the map's pay bands: posted pay, else the institution's IPEDS
  # faculty average on a full-time faculty posting, else the staff estimate
  # (UW salary book median, or the IPEDS average for the staff category).
  mutate(
    .faculty_avg = Appointment == "Faculty/instructor (non-adjunct)" & !is.na(Faculty_Avg_Salary),
    .fallback_value = ifelse(.faculty_avg, Faculty_Avg_Salary, Est_Pay),
    .fallback_unit = ifelse(.faculty_avg, "year", Est_Pay_Unit),
    .Pay_Value = posting_pay_value(Pay_Min, Pay_Max, Pay_Unit, .fallback_value, .fallback_unit)$value,
    .Pay_Unit = posting_pay_value(Pay_Min, Pay_Max, Pay_Unit, .fallback_value, .fallback_unit)$unit
  ) %>%
  select(Institution, Title, Location, Appointment, `Posted Pay`, `Typical pay (est.)`, `Avg. Salary, Full-Time Instructional Staff (IPEDS)`,
         `Posted / listed`, Link, .Pay_Value, .Pay_Unit, .Map_Name, .Job_Type, .Not_Marked)

hesum_he <- read.csv(data_file("allsum_he.csv")) %>%
  validate_and_pad_schema(c("Category", "Archive_Date", "Institution", "Job_Type", "sum"), "allsum_he.csv", on_missing = note_load_issue) %>%
  filter(Category != "Uncategorized")

hesum_he$Archive_Date <- as.Date(hesum_he$Archive_Date)
hesum_he <- latest_snapshot_per_week(hesum_he)

# Same gap-filling as k12sum above -- a Category/Institution/Job_Type
# combination with zero postings in a given week is simply missing from
# the source aggregation, not an explicit 0.
hesum_he <- hesum_he %>%
  tidyr::complete(Category, Archive_Date, Institution, Job_Type, fill = list(sum = 0))
he_dates <- sort(unique(hesum_he$Archive_Date))
hesum_he$Category<- as.factor(hesum_he$Category)

list2env(trend_aggregates(k12sum, hesum_he), environment())  # last_refreshed_date, k12sum_agg, hesum_he_agg

#--------------------------------------------------
# Simple rollups -- a 2026-08-04 audit found several badly-oversized,
# artificially-merged categories (K-12 "Special Education" alone was 3,239
# postings; HE "CTE" was 5,834, three times the next-largest real
# category) and split them into coherent sub-groups. That's more accurate,
# but too many categories at once makes the longitudinal line charts an
# unreadable tangle -- and a first attempt at an "Aggregated" view that
# just undid those specific splits (13-16 categories) turned out to still
# be nearly as busy as "Detailed" (16-18 categories), not a real second
# option. "Simple" instead collapses every detailed category into ~5 broad
# groups chosen from real posting volume (see git history for the specific
# percentages), matching how school/college staffing is actually organized
# -- e.g. K-12 elementary-generalist vs special-ed vs secondary-subject vs
# CTE vs enrichment, HE by division. Both levels stay available via a
# toggle rather than picking one and losing the other. The maps are edjobs
# k12_collapse_map / he_collapse_map (0.155.0).
#--------------------------------------------------

k12nowsum_agg <- k12nowsum %>%
  mutate(Broad_Category = dplyr::recode(Broad_Category, !!!k12_collapse_map)) %>%
  group_by(Broad_Category, District) %>%
  summarize(Sum = sum(Sum), .groups = "drop")

henowsum_he_agg <- henowsum_he %>%
  mutate(Category = dplyr::recode(Category, !!!he_collapse_map)) %>%
  group_by(Category, Institution, Job_Type) %>%
  summarize(Sum = sum(Sum), .groups = "drop")

#--------------------------------------------------
# Category colors: the edjobs palettes (0.155.0; R/app_constants.R says how
# they are built).
#--------------------------------------------------

# Appointment colors retained for any future split view. The current
# faculty-trends table now filters its underlying Job_Type directly.
HE_JOB_TYPE_COLORS <- c(
  "Faculty/instructor (non-adjunct)" = "#2a78d6",
  "Adjunct/Part-Time"  = "#eb6834"
)

#--------------------------------------------------
# Teaching and faculty history (k12jobanalysis.csv/facultydata.csv are
# filtered that way upstream): the trend tabs and the vacancy rate, and
# "new this week" until the every-role files below hold two weeks.
#--------------------------------------------------


# New by Posting_ID and by title + location + District (edjobs find_k12_new_postings(); Mike chose rule A, 2026-11-21).
k12_new_this_week <- find_k12_new_postings(k12_history)

if (!is.null(k12_recent)) k12_new_this_week <- find_k12_new_postings(k12_recent)

#--------------------------------------------------
# Combined map dataset -- one row per K-12 district or HE institution,
# merging each entity's existing location/salary reference data with a
# live current-openings count, a couple of sample current titles, and a
# new-this-week count (reusing k12_new_this_week/he_new_this_week above,
# every role, so it's the same definition of "new" as the Jobs tabs' New
# This Week button, not a separate metric).
#--------------------------------------------------
list2env(k12_map_counts(combineddata, k12_new_this_week), environment())  # k12_current_counts, _sample_titles, _weekly_new

# Teacher-only current postings (k12_history is already scoped to
# position == "Teacher", same as the Teacher Trends tabs), for a vacancy
# rate scoped consistently with its denominator (Teachers_Total_FTE from
# CCD, also teacher-only) -- dividing ALL open postings (bus drivers,
# coaches, custodians, etc. included) by teacher FTE would overstate the
# rate by mixing categories that don't correspond to each other.
# Vacancy rate needs a minimum FTE (edjobs VACANCY_RATE_MIN_FTE, 10) to be a meaningful comparison -- 1
# opening out of 1 teacher is a "100%" rate that isn't really comparable
# to Laramie County's ~5% on a base of 1,067 teachers. Currently a no-op
# against real data (every WY district/institution has 15+ FTE), but
# keeps a future small entity from producing a noisy, misleading rate.

# Live links for the Summary tables' source footnotes -- see
# salary_scrapers.R / ipeds_salary_scraper.R's own header comments for why
# these are the canonical pages to check if a fetch ever starts failing. (IPEDS_SALARY_SOURCE_URL is edjobs's.)
WSBA_SALARY_SOURCE_URL <- "https://sites.google.com/wsba-wy.org/my-wsba/wy-education-salaries"

# The Districts tab's pay and budget columns, their map popup lines, the compare plot's bars and the footnote's
# state paragraphs (edjobs district_spec(), step 7 slice 3 part 3, 2026-11-21).
# WSBA's base salary for the current and prior school year (the prior label is the same range shifted back a year,
# prior_school_year_label()), WDE's average teacher salary and the superintendent's salary.
DISTRICT_SPEC <- district_spec(
  columns = list(
    district_column("Teacher Base Salary (%s)", value = "Teacher_Base_Salary", year_col = "Salary_Year",
                    year_fallback = "current year", card = "Base Starting Salary:"),
    district_column("Teacher Base Salary (%s)", value = "Teacher_Base_Salary_Prior_Year", year_col = "Salary_Year",
                    year_fallback = "prior year", prior_year = TRUE),
    district_column("Teacher Avg Salary (%s WDE)", value = "Teacher_Avg_Salary", year_col = "WDE_Salary_Year",
                    year_fallback = "2025-26", card = "Avg Salary (WDE):"),
    district_column("Superintendent Salary", value = "Superintendent_Salary")
  ),
  popup_lines = list(
    district_popup_line("Teacher base salary", "Teacher_Base_Salary", also = "Teacher_Base_Salary_Prior_Year",
                        also_label = " prior year", year_col = "Salary_Year"),
    district_popup_line("Average teacher salary", "Teacher_Avg_Salary", year_col = "WDE_Salary_Year", suffix = " (WDE)"),
    district_popup_line("Superintendent salary", "Superintendent_Salary")
  ),
  compare_bars = c("Base Starting Salary" = "Teacher_Base_Salary", "Average Salary (WDE)" = "Teacher_Avg_Salary"),
  compare_y_title = "Annual Salary ($)",
  # Salary_Year and Salary_Source are the same for every district (one WSBA document covers all 48 for one school
  # year), so they are a footnote with a live link rather than a column repeating one value.
  source_notes = list(
    district_source_note("Base salary data:", "Salary_Source", year_col = "Salary_Year", url = WSBA_SALARY_SOURCE_URL,
                         url_text = "wsba-wy.org"),
    district_source_note("Average teacher salary data:", "WDE_Salary_Source", year_col = "WDE_Salary_Year",
                         url = "https://edu.wyoming.gov/data/staff-member-collection/", url_text = "edu.wyoming.gov",
                         require_year = FALSE)
  ),
  saipe_scope_note = ". District-level (unlike the county context above).",
  saipe_standin_note = "A charter school or early-childhood center has no Census poverty estimate of its own; it shows its surrounding district's estimate (marked \"Surrounding district\").",
  page_length = 48,
  shared_vacancy_note = "combined Sheridan + Gillette figure -- see note below"
)


# Map rows (edjobs k12_map_rows() / he_map_rows(), slice 4): Wyoming's own columns are its WSBA base pay, WDE
# average pay and superintendent pay. Sheridan College and Gillette College (flagged by Salary_Note) share one
# IPEDS faculty count, so both show their pooled postings over it (share_rate_by_salary_note), labelled by
# Vacancy_Rate_Shared; once IPEDS reports them apart (fetch_sheridan_gillette_split_check()), the note goes and each
# shows its own rate.
map_k12 <- k12_map_rows(mapdata2_k12, k12_current_counts, k12_sample_titles, k12_weekly_new, k12_teacher_current_counts,
                        columns = c("Teacher_Base_Salary", "Teacher_Base_Salary_Prior_Year", "Teacher_Avg_Salary",
                                    "Teacher_Avg_Base_Salary", "WDE_Salary_Year", "WDE_Salary_Source",
                                    "Superintendent_Salary", "Superintendent_Contract_Days"),
                        # Weston 7's CCD enrollment counts the statewide online K-8 program enrolled through Upton
                        # Elementary and Upton Middle (WDE's virtual-programs page), whose teachers aren't in its FTE:
                        # 859 students over 24 FTE (2024) read 35.8 per teacher against a state median of 11.5.
                        ratio_notes = c("Weston County School District 7" = paste(
                          "its enrollment includes a statewide online K-8 program whose teachers aren't in its",
                          "teacher count")))

# Current counts, sample titles and new-this-week counts per map dot; new-this-week postings are counted on the dot
# their current posting is on.
list2env(he_map_counts(ccdata, he_new_this_week), environment())  # he_current_counts, _sample_titles, _weekly_new

map_he <- he_map_rows(mapdata2_he, he_current_counts, he_sample_titles, he_weekly_new, he_faculty_current_counts,
                      columns = "Salary_Note", share_rate_by_salary_note = TRUE)

# One dot per branch campus or site with current postings: its own count,
# new-this-week and sample titles, its town's county context (the ACS figures
# a district in that county shows), and no institution-wide figures (salary,
# vacancy rate, enrollment), which stay on the main campus dot.
he_county_context <- he_county_context_table(map_k12, map_he)
map_he_campus <- he_campus_map_rows(he_campus_points, mapdata2_he, he_current_counts, he_sample_titles,
                                    he_weekly_new, he_county_context)
list2env(add_he_campus_dots(map_he, map_he_campus), environment())  # he_other_site_counts; map_he with the campus dots

list2env(map_scales(map_k12, map_he), environment())  # combined_map_data, vacancy_rate_domain, vacancy_rate_palette

map_county_choices <- county_choices(combined_map_data, "Wyoming")

# Map marker size/color -- radius (edjobs map_marker_radius()) scaled by sqrt(CurrentCount), not
# CurrentCount directly, since a circle's perceived size is its area, not
# its radius (linear scaling would visually overstate the gap between a
# 10-opening and a 100-opening district). Color is a single-hue sequential
# ramp on Vacancy_Rate (a bounded 0-100% "severity" dimension that pairs
# naturally with size-as-volume) rather than salary, which would need two
# separate ramps for K-12 vs. HE's different pay scales. Domain is fixed
# from the full unfiltered dataset so the color scale (and legend) don't
# shift as the K-12/HE checkbox filter changes what's on screen.

#--------------------------------------------------
# UI (bslib / Bootstrap 5)
#--------------------------------------------------
# Each page's value is the old shinydashboard tabName, so the map's "View N matching jobs" link (nav_select) and the
# boot smoke test's set_inputs(sidebar_tabs = ...) keep working unchanged.
data_sources_footer <- sources_footer(
  "each employer's own job board (every posting links to it) and the Wyoming School Boards Association vacancies list.",
  source_dates,
  published_data_note(DATA_DIR),
  tags$p(paste0("Wyoming School Boards Association, salary settlements", footer_retrieved("WSBA salaries", source_dates),
                "; Wyoming Department of Education, Staff Member Collection, WDE602", footer_retrieved("WDE602", source_dates),
                "; University of Wyoming salary book", footer_retrieved("UW salary book", source_dates), "."))
)

# The page frame, header CSS/JS and navbar are edjobs's dashboard_page() (slice 4).
ui <- dashboard_page(
  "Wyoming", footer = data_sources_footer,

  # ------------------ Global Introduction ------------------
  # Home tab: edjobs's home_tab_panel() (step 7 slice 2b).
  home_tab_panel("Wyoming", "each district's own job board, read twice a week, or the Wyoming School Boards Association vacancies list for districts without one.",
    last_refreshed_date, "Developed by Mike Bostick and Mark Perkins"),

  # Map tab: the layout, filters and shared text are edjobs's map_tab_panel(); this is Wyoming's own text.
  map_tab_panel(
    "Wyoming",
    about = list(
      p("Only locations with current openings are shown. Circle size reflects current openings; color reflects teacher/faculty vacancy rate where available. Click a marker to jump to its filtered Jobs Table.")
    ),
    partial_note = "A red 'Partial' badge marks a district without a job-board platform: its postings come from its own website and the Wyoming School Boards Association's statewide list, or from that list only. Either can miss openings, so its current-openings count is a floor, not a complete count.",
    map_note = "Only locations with current openings are shown. Circle size = current openings; color = vacancy rate. A red \"Partial\" badge marks a count that is a floor. ",
    county_choices = map_county_choices, pay_bands = PAY_BANDS, he_place_note = he_place_note
  ),

  # ------------------ K-12 ------------------
  nav_menu(
    "K-12", icon = icon("school"),
    # K-12 Jobs tab: the layout and filters are edjobs's jobs_tab_panel(); this is Wyoming's pay note.
    jobs_tab_panel("k12", pay_note = list(POSTED_LISTED_NOTE, board_unchanged_note(sum(grepl("board unchanged since", combineddata$`Posted / listed`, ignore.case = TRUE))), " ", paste0("Posted Pay is the pay the job posting itself states (hourly, daily, annual, or a season stipend, as written); blank where the posting gives no figure. ",
        "Typical pay (BLS est.) fills in where the posting states none: the Bureau of Labor Statistics' ",
        if (!is.na(oews_year)) paste0("May ", oews_year, " ") else "",
        "median pay for that role in the posting's region (hover for the role and area; OEWS, all employers, not just schools), so treat it as a regional estimate, not this job's offer. "),
        "Teacher Starting Base is the district's published starting base salary for teachers (BA Step 1, Source: WSBA), shown on teaching postings only. Role Avg Salary is the average total compensation the Wyoming Department of Education reports (Source: WDE602) for that job category in that district (e.g. Teacher, Admin, Aide, Bus Driver, Custodial). It is blank where WDE602 has no matching category, such as substitutes and coaches."), last_seen = TRUE),
    # K-12 Districts tab: edjobs's k12_districts_panel() (step 7 slice 2b); this state's text and salary card.
    k12_districts_panel(sort(unique(mapdata2_k12$Name)), c("Laramie County School District 1", "Natrona School District 1"),
      openings_note = "postings in this week's scrape (all job types) and those new since last week. Posting Data says whether the count is complete (the district's own board) or a floor (only the WSBA statewide list).",
      directory_notes = tagList(
        p(tags$strong("Salaries: "), "starting base for a bachelor's-degree teacher at step 1 and the superintendent's salary (WSBA salary settlements); average teacher pay (WDE602)."),
        p(tags$strong("County and poverty: "), "county median household income, median rent, mining/energy share of jobs and 5-year population change (Census American Community Survey 5-year estimates, with 90% margins of error); school-age children in poverty for the district (Census SAIPE), with its approximate 90% range.")),
      directory_source = "see each group above; full definitions in the District Benchmarks download's (?) on the Data tab.",
      compare_blurb = "Select up to four school districts to evaluate staffing demand, compensation benchmarks, and community demographics side-by-side.",
      salary_card = dash_card("Starting Base & Average Salary",
          withSpinner(plotlyOutput("k12_compare_salary_plot", height = "360px")),
          info = help_popover("Teacher salaries",
            p(tags$strong("Base Starting Salary: "), "the district's published starting salary for a teacher with a bachelor's degree, step 1."),
            p(tags$strong("Average Salary (WDE): "), "the average total pay of the district's teachers."),
            source = "Wyoming School Boards Association salary settlements (starting base); Wyoming Department of Education, Staff Member Collection, WDE602 (average).")),
      openings_source = "each district's own job board, or the Wyoming School Boards Association vacancies list."),
    # K-12 Trends tab: edjobs's k12_trends_panel() (step 7 slice 2b); the note on old board ads (edjobs
    # flag_stale_board_postings(), 2026-11-24; history restated 2026-11-26; METHODS.md "Old board ads").
    k12_trends_panel(k12nowsum, k12sum, counting_note = tagList(
      tags$strong("How postings are counted: "),
      "a job listed on both a district's own board and WSBA's statewide list counts once, from the district's board. ",
      "Board ads posted (or closing) before the July 1 that began the previous school year aren't counted, in any week shown ",
      "(each week by its own date), except substitute pools and jobs districts advertise all year (bus drivers, paraprofessionals, ",
      "custodians, food service, coaches).")),
    k12_spells_panel(durations_live = LISTING_DURATIONS_LIVE)
  ),

  # ------------------ Higher Ed ------------------
  nav_menu(
    "Higher Ed", icon = icon("building-columns"),
    # Higher Ed Jobs tab: the layout and filters are edjobs's jobs_tab_panel(); this is Wyoming's pay note.
    jobs_tab_panel("he", pay_note = list(POSTED_LISTED_NOTE, "Posted Pay is the pay the job posting itself states (hourly, annual, or per credit hour, as written); blank where the posting gives no figure. Typical pay (est.) fills in for salaried staff postings that state none, not this job's offer: for the University of Wyoming, the median salary of UW staff with the same title in UW's published salary book; for the other colleges, the college's average pay for its full-time staff in that job category (IPEDS). Hover for the source. Hourly and student jobs get no estimate. Avg. Salary, Full-Time Instructional Staff is the college's IPEDS average for full-time instructional staff on 9- to 12-month contracts, all ranks (via the Urban Institute), not this job's offer.")),
    # Higher Ed Colleges tab: edjobs's he_colleges_panel() (step 7 slice 2b); Wyoming's Salaries and County notes.
    he_colleges_panel(sort(unique(mapdata2_he$Name)), c("University of Wyoming", "Laramie County Community College"),
      salaries_note = "IPEDS average salary of full-time instructional staff on 9- to 12-month contracts, all ranks, for the latest three years, and the professor-rank average.",
      county_note = "the college's county's median income and rent (Census American Community Survey 5-year estimates)."),
    # Higher Ed Trends tab: edjobs's he_trends_panel() (step 7 slice 2b).
    he_trends_panel(henowsum_he, hesum_he),
    he_spells_panel(durations_live = LISTING_DURATIONS_LIVE)
  ),

  # ------------------ Data & community ------------------
  # Data tab: the layout and the text both states share are edjobs's data_tab_panel(); this is Wyoming's own text.
  data_tab_panel(
    tiles = list(
      data_tile("download_active_k12",
                "All current public school job openings in Wyoming with standardized titles, positions, locations, links, and district/role salary benchmarks.",
                sources = "each district's own job board, or the Wyoming School Boards Association vacancies list; Typical pay: BLS Occupational Employment and Wage Statistics; Teacher Starting Base: WSBA salary settlements; Role Avg Salary: WDE602."),
      data_tile("download_history_k12",
                paste0("Every teaching posting in every update since August 2024", rows_phrase(download_rows(data_file("k12jobanalysis.csv"))),
                       ", with subject categories. Teaching jobs only.")),
      data_tile("download_spells",
                "Each posting's first and last week on the boards this dashboard tracks, with NCES LEAID, days listed, and subject flags (STEM, SPED, etc.). Not a time-to-fill measure: see the note on the Listing Duration tab."),
      data_tile("download_district_benchmarks",
                "District profiles: NCES LEAID, WSBA base salaries, WDE avg salaries, NCES teacher FTE & enrollment, student-to-teacher ratios, and Census poverty/rent.",
                heading = "District Benchmarks",
                sources = "WSBA salary settlements; WDE602; NCES Common Core of Data (via the Urban Institute); Census American Community Survey 5-year estimates and SAIPE."),
      data_tile("download_wde_staff",
                "Wyoming Dept of Education staffing matrix: average total & base salaries and FTE counts for the 48 school districts and 3 charter schools across 30+ assignment categories.",
                icon = "users", heading = "WDE602 Staff Matrix", label = "WDE602 Matrix (CSV)",
                sources = "Wyoming Department of Education, Staff Member Collection (WDE602).",
                dictionary_file = "wde602_district_staff_salaries.csv"),
      data_tile("download_history_he",
                paste0("Every faculty and adjunct posting in every update since August 2024 (no staff postings), across Wyoming's 8 community colleges and the University of Wyoming",
                       rows_phrase(download_rows(data_file("facultydata.csv"))), ".")),
      data_tile("download_he_spells"),
      data_tile("download_he_benchmarks"),
      data_tile("download_weekly_totals",
                "Open posting counts per district at each update (twice a week), all job types. Postings, not vacancies.",
                label = "K-12 Weekly Totals (CSV)"),
      data_tile("download_he_weekly_totals",
                "Open posting counts per college at each update (twice a week), all job types. Postings, not vacancies."),
      data_tile("download_dictionary")
    ),
    dictionary = data_dictionary,
    provenance_title = "Data Provenance & Methodology",
    provenance_intro = "This project integrates 7 primary public data layers, updated twice a week (job postings) or when each federal or state source publishes (yearly for most):",
    provenance_headers = c("Data Layer", "Source Organization", "Update Cadence", "Scope & Description"),
    provenance_table_class = "table table-striped table-hover", provenance_table_style = "font-size: 13px;",
    provenance_rows = list(
      data_provenance_row(layer = "Job Openings", source = "District Hiring Portals & Statewide Feeds",
                          cadence = "Twice weekly", badge = "success",
                          description = "Read from each district's job board (AppliTrack, SchoolSpring, Red Rover, TedK12, Paylocity, or its own website), WSBA's statewide vacancies list, and each college's board (NEOGOV, PeopleAdmin, UW's Oracle site). A job listed on both a district board and WSBA counts once; board ads from before the previous school year are left out (except substitute pools and jobs advertised all year); postings are sorted into role categories."),
      data_provenance_row(layer = "Starting Base Salaries", source = "Wyoming School Boards Association (WSBA)", cadence = "Annual",
                          description = paste0("Starting base salary for a teacher with a bachelor's degree (step 1) and the superintendent's salary, from WSBA's salary documents; ",
                                               sum(!is.na(mapdata2_k12$Teacher_Base_Salary)), " districts on the map have a starting base.")),
      data_provenance_row(layer = "Average Salaries by Role", source = "Wyoming Department of Education (WDE602)", cadence = "Annual",
                          description = "Official state collection reporting actual average total compensation and FTE for teachers, administrators, counselors, aides, and support staff across all districts."),
      data_provenance_row("ccd_staffing", layer = "Staffing Headcounts & FTE"),
      data_provenance_row("ipeds_pay",
                          description = "Average salaries of full-time instructional staff on 9- to 12-month contracts (all ranks and full professor rank) for Wyoming's 7 community colleges, Gillette College, and the University of Wyoming."),
      data_provenance_row("county"),
      data_provenance_row("student_need")
    ),
    citation = "Bostick, M., & Perkins, M. (2026). Wyoming Education Jobs Dashboard: Longitudinal Staffing Demand, Compensation, and Socioeconomic Context. ",
    repo_url = "https://github.com/bostickmike/Wyoming-Education-Jobs-Dashboard"
  ),

  nav_spacer(),
  feedback_nav_item(FEEDBACK_REPO_DEFAULT)
)


#--------------------------------------------------
# Server
#--------------------------------------------------
server <- function(input, output, session) {
  # Outputs and observers both states share (edjobs dashboard_server_shared(), step 7 slice 1, 2026-11-21). This
  # state's own blocks follow and read the reactives it returns.
  shared <- dashboard_server_shared(input, output, session,
                                    data = mget(dashboard_server_data_names(), inherits = TRUE),
                                    state_name = "Wyoming", feedback_repo = FEEDBACK_REPO_DEFAULT,
                                    timezone = "America/Denver",
                                    map_view = list(lng = -107.5, lat = 43, zoom = 7), he_page_length = 9,
                                    he_shared_salary_note = "Shared salary & vacancy-rate reporting w/ Sheridan & Gillette",
                                    district_spec = DISTRICT_SPEC, durations_live = LISTING_DURATIONS_LIVE,
                                    presence_repo = "bostickmike/Wyoming-Education-Jobs-Dashboard")
  k12_not_marked_only <- shared$k12_not_marked_only
  selected_district <- shared$selected_district
  selected_k12_query <- shared$selected_k12_query
  selected_k12_type <- shared$selected_k12_type
  selected_pay_band <- shared$selected_pay_band
  map_filtered <- shared$map_filtered
  filtered_hesum <- shared$filtered_hesum


  output$download_wde_staff <- downloadHandler(
    filename = function() { paste0("wyoming_wde602_staff_salaries_", Sys.Date(), ".csv") },
    content = function(file) {
      file.copy(data_file("wde602_district_staff_salaries.csv"), file)
    }
  )

}

shinyApp(ui, server)
