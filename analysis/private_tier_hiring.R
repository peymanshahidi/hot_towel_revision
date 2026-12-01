# Run from writeup with make private-tier-hiring.
suppressPackageStartupMessages(library(data.table))
suppressPackageStartupMessages(library(fixest))

# Opening eligibility is independent of applicant experience and hiring.
openings <- as.data.table(readRDS("../etl/transformed/openings.rds"))[
    cell %in% c("403", "402") & is.first.opening & !bad & visibility != "private",
    .(economic_opening = as.character(economic_opening), employer, cell, tier)]
stopifnot(!anyDuplicated(openings$economic_opening), !anyDuplicated(openings$employer))

fields <- c("application", "economic_opening", "contractor", "hr_charge_rate",
            "prior_earnings", "prior_hours", "status", "createdtype")
raw <- readRDS("../etl/transformed/applications.rds")
setDT(raw)
hidden_first <- raw$is.first.opening & raw$cell %in% c("402", "403")
apps <- raw[which(hidden_first), ..fields]
rm(raw)
invisible(gc())
apps[, economic_opening := as.character(economic_opening)]
apps <- merge(openings, apps, by = "economic_opening")
apps <- apps[is.finite(hr_charge_rate) & hr_charge_rate > 0.01 &
             is.finite(prior_hours) & prior_hours >= 0 &
             is.finite(prior_earnings) & prior_earnings >= 0]
stopifnot(!anyNA(apps[, .(application, contractor, status, tier, createdtype)]),
          !anyDuplicated(apps$application))
apps[, hired := as.integer(status == "filled")]
apps[, log_bid := log2(hr_charge_rate)]
apps[, earnings := log2(1 + prior_earnings)]
apps[, hours := log2(1 + prior_hours)]
apps[, workers := uniqueN(contractor), by = economic_opening]
apps <- apps[workers >= 2]

# Each observation is one application. Opening effects absorb tier levels.
# The high-tier interaction directly estimates the high-minus-low difference.
slopes <- function(data, measure) {
    data <- copy(data)
    data[, experience := get(measure)]
    fit <- feols(hired ~ experience + i(tier, experience, ref = "Low Tier") +
                     log_bid + i(tier, log_bid, ref = "Low Tier") | economic_opening,
                 data, vcov = ~economic_opening + contractor)
    stopifnot(nobs(fit) == nrow(data))
    b <- coef(fit)
    V <- vcov(fit)
    critical <- qt(.975, degrees_freedom(fit, type = "t"))
    terms <- list(low = "experience",
                  medium = c("experience", "tier::Medium Tier:experience"),
                  high = c("experience", "tier::High Tier:experience"),
                  difference = "tier::High Tier:experience")
    lapply(terms, function(t) {
        effect <- sum(b[t])
        radius <- critical * sqrt(sum(V[t, t, drop = FALSE]))
        100 * c(estimate = effect, lower = effect - radius, upper = effect + radius)
    })
}

number <- function(n) formatC(n, format = "d", big.mark = ",")
ci <- function(x) sprintf("$%.3f$ [$%.3f, %.3f$]", x[1], x[2], x[3])
row <- function(...) paste0(paste(..., sep = " & "), " \\\\")
parameters <- list()
model_rows <- character()
sample_rows <- character()
for (cell_id in c("403", "402")) {
    pool <- apps[cell == cell_id]
    arm <- if (cell_id == "403") "Ambiguous" else "Explicit"
    sets <- pool[, .(applications = .N, hires = sum(hired),
                     earnings_vary = uniqueN(earnings) > 1,
                     hours_vary = uniqueN(hours) > 1,
                     earnings_sd = sd(earnings), hours_sd = sd(hours)), by = economic_opening]
    contested <- sets[hires > 0 & hires < applications, economic_opening]
    sample_rows <- c(sample_rows, row(arm, number(nrow(sets)), number(nrow(pool)),
        number(sum(pool$hired)), number(sum(sets$hires == 0)), number(sum(sets$hires > 1)),
        sprintf("%.1f / %.1f", 100 * mean(sets$earnings_vary), 100 * mean(sets$hours_vary))))
    parameters[[paste0(arm, "WithinSD")]] <- sprintf("%.1f and %.1f",
        median(sets$earnings_sd), median(sets$hours_sd))
    for (measure in c("earnings", "hours")) {
        s <- slopes(pool, measure)
        selected <- slopes(pool[economic_opening %in% contested], measure)
        model_rows <- c(model_rows, row(arm, measure, sprintf("$%.3f$", s$low[1]),
            sprintf("$%.3f$", s$medium[1]), sprintf("$%.3f$", s$high[1]),
            ci(s$difference), ci(selected$difference)))
        if (measure == "earnings") parameters[[paste0(arm, "HiringGap")]] <- ci(s$difference)
    }
}
parameters$PrivateTierSlopeRows <- model_rows
parameters$PrivateTierSampleRows <- sample_rows
definitions <- vapply(names(parameters), function(name) {
    sprintf("\\newcommand{\\%s}{%s}", name, paste(parameters[[name]], collapse = "\n"))
}, character(1))
writeLines(definitions, "../writeup/params_private_tier_hiring.tex")
