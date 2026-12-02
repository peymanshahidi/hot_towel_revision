# Run from writeup with make private-tier-hiring.
suppressPackageStartupMessages(library(data.table))
suppressPackageStartupMessages(library(fixest))

# Opening eligibility is independent of applicant experience and hiring.
openings <- as.data.table(readRDS("../etl/transformed/openings.rds"))[
    cell %in% c("403", "402") & is.first.opening & !bad & visibility != "private",
    .(economic_opening = as.character(economic_opening), employer, cell, tier)]
stopifnot(!anyDuplicated(openings$economic_opening), !anyDuplicated(openings$employer))

fields <- c("application", "economic_opening", "contractor", "hr_charge_rate",
            "prior_earnings", "prior_hours", "status", "createdtype", "date",
            "employer_offer_decision_timestamp", "hourly_rate_snap")
raw <- readRDS("../etl/transformed/applications.rds")
setDT(raw)
hidden_first <- raw$is.first.opening & raw$cell %in% c("402", "403")
apps <- raw[which(hidden_first), ..fields]
rm(raw)
invisible(gc())
apps[, economic_opening := as.character(economic_opening)]
apps <- merge(openings, apps, by = "economic_opening")
stopifnot(!anyNA(apps[, .(application, contractor, status, tier, createdtype, date)]),
          !anyDuplicated(apps$application))
apps[, contractor := as.character(contractor)]
apps[, hired := as.integer(status == "filled")]
apps[, hires := sum(hired), by = economic_opening]
choices <- apps[hires == 1L]
choices[, decision_day := as.Date(employer_offer_decision_timestamp[hired == 1L], tz = "UTC"),
        by = economic_opening]
choices <- choices[date <= decision_day]
choices[, eligible := .N >= 2 && sum(hired) == 1L && uniqueN(contractor) == .N &&
            all(is.finite(hr_charge_rate) & hr_charge_rate > .01 &
                is.finite(prior_earnings) & prior_earnings >= 0 &
                is.finite(prior_hours) & prior_hours >= 0), by = economic_opening]
choices <- choices[eligible == TRUE]
choices[, price := hr_charge_rate]
choices[, earnings := log2(1 + prior_earnings)]
choices[, invited := as.integer(createdtype == "client")]
choices[, missing_profile := as.integer(!is.finite(hourly_rate_snap) | hourly_rate_snap <= 0)]
choices[, profile := fifelse(missing_profile == 1L, 0, log2(1 + pmax(hourly_rate_snap, 0)))]
choices[, group := factor(paste0(cell, substr(as.character(tier), 1, 1)))]

# With unrestricted worker effects, one-directional wins can be fit perfectly.
# Keep candidates linked back to the winner by a directed path of hiring choices.
choice_overlap <- function(data) {
    edges <- data[, .(winner = as.character(contractor[hired == 1L]),
                      worker = as.character(contractor)), by = economic_opening]
    ids <- unique(edges$worker)
    winner <- match(edges$winner, ids)
    worker <- match(edges$worker, ids)
    # For a square adjacency matrix with a full diagonal, dmperm's irreducible
    # diagonal blocks are precisely the strongly connected components.
    diagonal <- seq_along(ids)
    graph <- Matrix::sparseMatrix(i = c(winner, diagonal), j = c(worker, diagonal),
                                  x = 1, dims = rep(length(ids), 2))
    blocks <- Matrix::dmperm(graph)
    component <- integer(length(ids))
    component[blocks$p] <- rep(seq_along(diff(blocks$r)), diff(blocks$r))
    connected <- component[winner] == component[worker]
    keep <- edges[which(connected),
                  .(economic_opening, contractor = worker)]
    matched <- data[keep, on = .(economic_opening, contractor), nomatch = NULL]
    matched[, options := .N, by = economic_opening]
    matched[options >= 2L]
}

overlap <- choice_overlap(choices)
ambiguous_only <- choice_overlap(choices[cell == "403"])
samples <- list("All" = choices, "Overlap" = overlap, "Overlap, worker FE" = overlap)
number <- function(x) formatC(x, format = "d", big.mark = ",")
rows <- character()
for (spec in names(samples)) {
    data <- samples[[spec]]
    effects <- if (spec == "Overlap, worker FE") "economic_opening + contractor" else "economic_opening"
    formula <- as.formula(paste("hired ~ group:price + group:earnings + group:invited +",
                                "group:profile + missing_profile |", effects))
    # Profiling out opening intercepts yields the conditional-logit choice probabilities.
    fit <- fepois(formula, data, vcov = ~economic_opening + contractor, glm.iter = 125)
    stopifnot(isTRUE(fit$convStatus), nobs(fit) == nrow(data))
    for (arm in c("403", "402")) {
        keys <- paste0("group", arm, c("L", "M", "H"), ":price")
        b <- coef(fit)[keys]
        stopifnot(all(is.finite(b)))
        contrast <- c(-1, 0, 1)
        gap <- sum(contrast * b)
        se <- sqrt(drop(contrast %*% vcov(fit)[keys, keys] %*% contrast))
        bounds <- gap + c(-1, 1) * qnorm(.975) * se
        arm_data <- data[cell == arm]
        row <- c(if (arm == "403") "Ambiguous" else "Explicit", spec,
                 number(uniqueN(arm_data$economic_opening)), number(nrow(arm_data)),
                 sprintf("$%.3f$", b), sprintf("$%.3f$ [$%.3f, %.3f$]", gap, bounds[1], bounds[2]))
        rows <- c(rows, paste0(paste(row, collapse = " & "), " \\\\"))
    }
}
writeLines(c(sprintf("\\newcommand{\\PrivatePriceRows}{%s}", paste(rows, collapse = "\n")),
             sprintf("\\newcommand{\\AmbiguousOnlyOverlap}{%s}",
                     number(uniqueN(ambiguous_only$economic_opening)))),
           "../writeup/params_private_tier_hiring.tex")
