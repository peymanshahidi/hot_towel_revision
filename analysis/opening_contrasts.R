# Run from writeup with make opening-contrasts.
suppressPackageStartupMessages(library(data.table))
suppressPackageStartupMessages(library(fixest))

# Collect the generated table rows and inline estimates in a single TeX input.
parameters <- list()
number <- function(x) formatC(x, format = "d", big.mark = ",")
interval <- function(x, digits) {
    fmt <- paste0("$%.", digits, "f$ [$%.", digits, "f,\\,%.", digits, "f$]")
    sprintf(fmt, x[1], x[2], x[3])
}
row <- function(...) paste0(paste(..., sep = " & "), " \\\\")

# The four means use different first openings (one per employer). Each cell
# carries the standard error of its opening mean from opening_experience.R.
sorting_gap <- function(cells, measure_name) {
    x <- as.data.table(cells)[measure == measure_name & tier %in% c("Low Tier", "High Tier")]
    stopifnot(nrow(unique(x[, .(tier, model)])) == 4L, nrow(x) == 4L)
    direction <- ifelse(x$tier == "High Tier", 1, -1)
    hidden <- x$model == "ShownPref = 0"
    base <- sum((direction * x$estimate)[hidden])
    shown <- sum((direction * x$estimate)[!hidden])
    variances <- x$std.error^2
    df <- sum(variances)^2 / sum(variances^2 / (x$sample.size - 1))
    margin <- qt(.975, df) * sqrt(sum(variances))
    delta <- shown - base
    list(hidden = base, shown = shown, effect = delta + c(0, -margin, margin),
         relative = 100 * delta / base)
}
app_cells <- readRDS("../computed_objects/compare_experience.rds")
hire_cells <- readRDS("../computed_objects/compare_experience_hired.rds")
gaps <- list("Applicant prior earnings" = sorting_gap(app_cells, "earnings"),
             "Applicant prior hours" = sorting_gap(app_cells, "hours"),
             "Hired worker prior earnings" = sorting_gap(hire_cells, "earnings"))
parameters$SortingGapRows <- vapply(names(gaps), function(label) {
    g <- gaps[[label]]
    row(label, sprintf("%.1f", 100 * g$hidden), sprintf("%.1f", 100 * g$shown),
        interval(100 * g$effect, 1))
}, character(1))
parameters$ApplicantEarningsGapPct <- sprintf("%.0f", gaps[[1]]$relative)
parameters$ApplicantHoursGapPct <- sprintf("%.0f", gaps[[2]]$relative)

openings <- as.data.table(readRDS("../etl/transformed/openings.rds"))
openings <- openings[test_cell_id %in% 399:405 & !bad & visibility != "private"]
openings[, shown := as.integer(contractor.shown == TRUE)]
openings[, economic_opening := as.character(economic_opening)]
stopifnot(!anyDuplicated(openings$economic_opening), !anyNA(openings$shown))

first <- openings[is.first.opening & (G4 | G5 | G6)]
stopifnot(!anyDuplicated(first$employer))
apps <- as.data.table(readRDS("../etl/transformed/small_applications.rds"))
organic <- apps[createdtype == "professional"]
stopifnot(!anyNA(organic$prior_hours), all(organic$prior_hours >= 0))
counts <- organic[, .(rookie = sum(prior_hours == 0),
                      intermediate = sum(prior_hours > 0 & prior_hours < 1000),
                      experienced = sum(prior_hours >= 1000)),
                  by = .(economic_opening = as.character(economic_opening))]
first <- merge(first, counts, by = "economic_opening", all.x = TRUE)
bins <- c("rookie", "intermediate", "experienced")
for (column in bins) set(first, which(is.na(first[[column]])), column, 0L)
first[, total := rookie + intermediate + experienced]
stopifnot(all(first$total == first$num_organic_applications))

count_contrast <- function(x, outcome) {
    visible <- x[shown == 1L][[outcome]]
    hidden <- x[shown == 0L][[outcome]]
    test <- t.test(visible, hidden)
    list(hidden = mean(hidden), effect = c(mean(visible) - mean(hidden), test$conf.int))
}
labels <- c(rookie = "Zero", intermediate = "More than zero, under 1,000",
            experienced = "1,000 or more", total = "All workers")
parameters$ApplicationCountRows <- vapply(names(labels), function(column) {
    low <- count_contrast(first[tier == "Low Tier"], column)
    high <- count_contrast(first[tier == "High Tier"], column)
    row(labels[[column]], sprintf("%.2f", low$hidden), interval(low$effect, 2),
        sprintf("%.2f", high$hidden), interval(high$effect, 2))
}, character(1))
percent_decline <- function(data, column) {
    contrast <- count_contrast(data, column)
    sprintf("%.0f", -100 * contrast$effect[1] / contrast$hidden)
}
low_tier <- first[tier == "Low Tier"]
parameters$OrganicLowNoviceDecline <- percent_decline(low_tier, "rookie")
parameters$OrganicLowExperiencedDecline <- percent_decline(low_tier, "experienced")

# Use billing fields as recorded, including credits and jobs without applications.
# The application hire flag and the contract assignment count are distinct.
stopifnot(!anyNA(openings$hours_90d), !anyNA(openings$charges_90d),
          all(openings$hours_90d >= 0))
discordant <- openings[num_hires == 0 & hours_90d > 0]
parameters$PositiveHoursNoHire <- number(nrow(discordant))
parameters$PositiveHoursWithAssignment <- number(sum(discordant$num_assignments > 0))
samples <- list("All openings" = openings, "First openings" = openings[is.first.opening == TRUE])
billing_rows <- list()
for (sample in names(samples)) {
    data <- samples[[sample]]
    results <- lapply(c("hours_90d", "charges_90d"), function(outcome) {
        fit <- feols(reformulate("shown", outcome), data, vcov = ~employer)
        c(coef(fit)[["shown"]], confint(fit, "shown"))
    })
    billing_rows[[sample]] <- row(sample, number(nrow(data)),
                                  interval(results[[1]], 2), interval(results[[2]], 2))
}
parameters$BillingRows <- unlist(billing_rows, use.names = FALSE)

definitions <- vapply(names(parameters), function(name) {
    sprintf("\\newcommand{\\%s}{%s}", name, paste(parameters[[name]], collapse = "\n"))
}, character(1))
writeLines(definitions, "../writeup/params_opening_contrasts.tex")
