# Summarize the eligible application records within each opening, then compare
# openings within each tier. Prior earnings and hours are logged before averaging.
opening_experience <- function(applications, population) {
    openings <- applications[, .(earnings = mean(log(prior_earnings)),
                                 hours = mean(log(prior_hours))),
                             by = .(economic_opening, tier, contractor.shown)]
    stopifnot(!anyNA(openings), nrow(openings) == uniqueN(openings$economic_opening))
    outcomes <- melt(openings, measure.vars = c("earnings", "hours"),
                     variable.name = "measure", value.name = "opening_mean")
    cells <- outcomes[, .(estimate = mean(opening_mean),
                          std.error = sd(opening_mean) / sqrt(.N),
                          sample.size = .N),
                      by = .(measure, tier, contractor.shown)]
    stopifnot(all(cells$sample.size >= 2))
    cells[, model := ifelse(contractor.shown == "TRUE", "ShownPref = 1", "ShownPref = 0")]
    cells[, outcome := paste0("Outcome:\n", population, "\nprior ", measure)]
    cells[, term := paste0("tier", tier)]
    cells[, margin := qt(0.975, sample.size - 1) * std.error]

    cells[, c("effect", "effect.se", "effect.lower", "effect.upper") := {
        stopifnot(.N == 2L, uniqueN(model) == 2L)
        difference <- estimate[model == "ShownPref = 1"] - estimate[model == "ShownPref = 0"]
        variances <- std.error^2
        se <- sqrt(sum(variances))
        df <- sum(variances)^2 / sum(variances^2 / (sample.size - 1))
        radius <- if (se == 0) 0 else qt(0.975, df) * se
        list(difference, se, difference - radius, difference + radius)
    }, by = .(measure, tier)]
    cells[, avg.effect := mean(estimate), by = .(measure, tier)]
    cells[, effect.pos := effect > 0]
    as.data.frame(cells)
}
