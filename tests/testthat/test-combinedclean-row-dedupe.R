# Unit tests for scripts/repair_combinedclean_row_duplicates.R's pure steps.
# The end-to-end repair (against the real archive) is covered indirectly by
# test-history-accumulator.R's equivalence check, which now dedupes the same
# way; these pin the row-level behaviour.

test_that("dedupe_raw_k12_rows drops only byte-identical rows", {
  df <- data.frame(
    title = c("Building Paraprofessional", "Building Paraprofessional",
              "Building Paraprofessional", "Assistant Track Coach", "Assistant Track Coach"),
    date_posted = NA_character_,
    position = c("Paraprofessional", "Paraprofessional", "Paraprofessional",
                 "AFFLERBACH ELEMENTARY", "HOBBS ELEMENTARY"),   # building distinguishes the coaches
    location = "When Filled",
    url = "https://www.applitrack.com/x/onlineapp/default.aspx?all=1",
    District = "Sweetwater County School District 1",
    stringsAsFactors = FALSE
  )
  res <- dedupe_raw_k12_rows(df)
  expect_equal(res$rows_removed, 2)                 # 3 identical paras -> 1
  expect_equal(nrow(res$data), 3)                   # 1 para + 2 distinct-building coaches
  expect_equal(sum(res$data$title == "Assistant Track Coach"), 2)
})

test_that("dedupe_raw_k12_rows is a no-op when there are no duplicates", {
  df <- data.frame(title = c("a", "b"), x = 1:2, stringsAsFactors = FALSE)
  res <- dedupe_raw_k12_rows(df)
  expect_equal(res$rows_removed, 0)
  expect_equal(nrow(res$data), 2)
})

test_that("drop_surplus_rows keeps first N of each signature in original order", {
  df <- data.frame(
    title = c("T", "T", "T", "U", "T"),
    Archive_Date = "2026-09-04",
    posting_id = c("a", "b", "c", "d", "e"),   # drifted column, must not affect matching
    District = "D",
    stringsAsFactors = FALSE
  )
  target <- data.frame(
    title = c("T", "T", "U"), Archive_Date = "2026-09-04", District = "D",
    stringsAsFactors = FALSE
  )
  res <- drop_surplus_rows(df, target, key_cols = c("title", "Archive_Date", "District"))
  expect_equal(res$rows_removed, 2)                 # 4 "T" rows -> keep 2
  expect_equal(res$data$posting_id, c("a", "b", "d"))  # first two "T"s + the "U"
})

test_that("drop_surplus_rows is a no-op when committed already matches the target multiset", {
  df <- data.frame(title = c("T", "U"), Archive_Date = "x", District = "D", stringsAsFactors = FALSE)
  res <- drop_surplus_rows(df, df, key_cols = c("title", "Archive_Date", "District"))
  expect_equal(res$rows_removed, 0)
  expect_equal(nrow(res$data), 2)
})

test_that("collapse_duplicate_posting_ids keeps the first row per posting_id", {
  # One posting's link on two rows distinct() kept (a board's own row and a WSBA copy of it with another town and
  # posted date; Campbell #1, 2026-11-27): one posting_id, one row.
  df <- data.frame(
    title = c("Teacher of the Visually Impaired", "Teacher of the Visually Impaired", "Aide"),
    location = c("Gillette, Wyoming", "Gillette", ""),
    date_posted = c("2026-03-05", "2026-09-22", "2026-09-20"),
    url = c("https://campbell.schoolspring.com/jobs/5567921", "https://campbell.schoolspring.com/?jobid=5567921",
            "https://example.org/jobs"),
    District = "Campbell County School District 1",
    posting_id = c("schoolspring:campbell.schoolspring.com:5567921", NA, NA),
    stringsAsFactors = FALSE
  )
  df$posting_id <- wy_k12_posting_id(df)
  expect_equal(df$posting_id[1:2], rep("schoolspring:5567921", 2))
  res <- collapse_duplicate_posting_ids(df, "test")
  expect_equal(res$location, c("Gillette, Wyoming", ""))
  expect_equal(anyDuplicated(res$posting_id), 0)

  # no-op (and silent) when every posting_id is already unique
  expect_identical(collapse_duplicate_posting_ids(res), res)
})

test_that("wy_k12_posting_id gives printable fallback IDs that a rebuild reproduces", {
  # Until 2026-11 the fallback parts were joined with "\r", which landed in the CSVs as a line break inside the
  # field. Real Big Horn SD1 posting from Archivek12_Data/combined_2026-10-30.csv, listed twice per building.
  row <- data.frame(title = "Career and Technical Education Teacher (Grades 6-12)",
                    location = "Rocky Mountain Middle/High School", date_posted = "2026-10-14",
                    url = "https://www.applitrack.com/bighorn1/onlineapp/jobpostings/view.asp?all=1",
                    District = "Big Horn School District 1", posting_id = NA_character_, stringsAsFactors = FALSE)
  other <- transform(row, location = "Rocky Mountain Elementary")
  rows <- rbind(row, row, other)
  id <- wy_k12_posting_id(rows)
  expect_false(any(grepl("[[:cntrl:]]", id)))
  expect_match(id[1], "^fb \\| big horn school district 1 \\| applitrack.com/bighorn1 \\| ")
  expect_equal(id[1], id[2])                       # identical rows: one posting (the distinct() drops the copy)
  expect_equal(sub("^.*#", "", id[c(1, 3)]), c("1", "2"))   # same title and date, another school: numbered
  # Rebuild path: the stored ID comes back in posting_id, new form or the old "fallback | ..." one.
  stored <- transform(rows, posting_id = id)
  expect_equal(wy_k12_posting_id(stored), id)
  old <- transform(rows, posting_id = paste("fallback", "big horn school district 1", tolower(url), sep = " | "))
  expect_equal(wy_k12_posting_id(old), id)
  # A misspelled district name gets the canonical one's ID.
  albany <- transform(row, District = "Albany County School District 1")
  expect_equal(wy_k12_posting_id(transform(row, District = "Albany Count School District 1")), wy_k12_posting_id(albany))
  # A real source ID still passes through.
  expect_equal(wy_k12_posting_id(transform(row, posting_id = "schoolspring:laramie1.schoolspring.com:5857967")),
               "schoolspring:laramie1.schoolspring.com:5857967")
})
