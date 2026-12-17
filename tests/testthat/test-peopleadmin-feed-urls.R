# PeopleAdmin's robots.txt disallows everything; only its public feed, /postings/search.atom, is read as an exception
# (edjobs ROBOTS_FEED_EXCEPTIONS). On 2026-12-15 four colleges whose Feed_URL was /postings/all_jobs were not requested.
test_that("every PeopleAdmin college's Feed_URL is the public feed robots_verdict() allows", {
  he <- read.csv(here::here("he_institution_registry.csv"), stringsAsFactors = FALSE)
  urls <- he$Feed_URL[he$Platform == "PeopleAdmin"]
  expect_gt(length(urls), 0)
  paths <- sub("^https?://[^/]+", "", urls)
  expect_match(paths, edjobs:::ROBOTS_FEED_EXCEPTIONS[["peopleadmin_atom_feed"]], perl = TRUE)
})
