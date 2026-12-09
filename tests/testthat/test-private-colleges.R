# The private colleges added 2026-12-09 (Mike: every degree-granting college with a campus in the state, nonprofit or
# for-profit, except online-only schools). WyoTech's Paylocity reader and its fixture are edjobs's (0.182.0).
test_that("Wyoming Catholic College's page gives its three openings through css_board_rules.csv", {
  html <- paste(readLines(test_path("fixtures", "cssboard_wyoming-catholic_2026-12-09.html"), warn = FALSE,
                          encoding = "UTF-8"), collapse = "\n")
  rule <- css_board_rule(css_board_rules(here::here("css_board_rules.csv")), "Wyoming Catholic College")
  d <- parse_css_board(html, url = "https://wyomingcatholic.edu/about/employment/", location = "Lander", rule = rule)
  expect_equal(d$Title, c("Assistant Professor, Open Specialization with Latin Proficiency", "Music Director",
                          "OIA Executive and Administrative Assistant"))
  expect_true(all(d$Location == "Lander"))
})

test_that("WyoTech's row keeps its Laramie jobs only", {
  he <- read_he_registry()
  w <- he[he$Institution == "WyoTech", ]
  expect_equal(w$Platform, "Paylocity")
  expect_equal(resolve_scraper_call("WyoTech")$keep_location, "WY$")
  expect_equal(nrow(keep_location_postings(data.frame(Location = c("Laramie, WY", "SD", "Evansville, IN")), "WY$")), 1)
})
