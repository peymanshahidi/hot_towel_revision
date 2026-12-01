#!/usr/bin/env Rscript

suppressPackageStartupMessages(
    library(HotTowelR)
)

df.openings <- readRDS("../etl/transformed/openings.rds") %>% as.data.frame %>% 
    mutate(
        log.num.apps = log(num_applications),
        any.interviews = I(num_organic_applicants_interviewed > 0),
        any.hires = I(num_hires > 0), 
        log.wage = log(mean_wage_over_contract),
        log.hours = log(hours),
        log.total_charge = log(pmax(total_charge, 0)),
        nps_score_cli = (nps_score_cli - mean(nps_score_cli, na.rm = TRUE))/sd(nps_score_cli, na.rm = TRUE), 
        average_feedback_to_contractor = (average_feedback_to_contractor - mean(average_feedback_to_contractor, na.rm = TRUE))/sd(average_feedback_to_contractor, na.rm = TRUE),
        average_feedback_to_client = (average_feedback_to_client - mean(average_feedback_to_client, na.rm = TRUE))/sd(average_feedback_to_client, na.rm = TRUE)
        )

df.all <- df.openings %>%
    filter(test_cell_id %in% 399:405, !bad, visibility != "private", num_applications > 0) %>%
    mutate(shown = as.integer(contractor.shown == TRUE))

to.estimate <- list(
    list(outcome = "log.num.apps", label = "Log num. applications", restrictions = "1==1"),
    list(outcome = "any.interviews", label = "Any interviews?", restrictions = "1==1"),
    list(outcome = "any.hires", label = "Any hires?", restrictions = "1==1"), 
    list(outcome = "log.wage", label = "Log wage of hired worker", restrictions = "mean_wage_over_contract > 0.25 & hours > 0.25 & total_charge > 0"),
    list(outcome = "log.hours", label = "Log hours-worked", restrictions = "mean_wage_over_contract > 0.25 & hours > 0.25 & total_charge > 0"),
    list(outcome = "log.total_charge", label = "Log total wage bill", restrictions = "total_charge > 0 & mean_wage_over_contract > 0.25 & hours > 0.25"),
    list(outcome = "average_feedback_to_contractor", label = "Feedback to worker", restrictions = "!is.na(average_feedback_to_contractor)"),
    list(outcome = "average_feedback_to_client", label = "Feedback to employer", restrictions = "!is.na(average_feedback_to_client)"),
    list(outcome = "nps_score_cli", label = "Recommend platform score", restrictions = "!is.na(nps_score_cli)")
    )


# Standardize the shown-minus-hidden contrast to the observed arm shares.
# The joint fit retains covariance when an employer contributes to multiple cells.
arm_average <- function(data, outcome, tier_label) {
    data$y <- as.numeric(data[[outcome]])
    data <- data[is.finite(data$y), ]
    data$cell <- factor(paste(data$arm, data$shown))
    fit <- felm(y ~ 0 + cell | 0 | 0 | employer, data = data)
    shares <- prop.table(table(data$arm))
    hidden <- paste0("cell", names(shares), " 0")
    shown <- paste0("cell", names(shares), " 1")
    b <- coef(fit)
    contrast <- setNames(numeric(length(b)), names(b))
    stopifnot(all(c(hidden, shown) %in% names(contrast)))
    contrast[hidden] <- -as.numeric(shares)
    contrast[shown] <- as.numeric(shares)
    delta <- sum(contrast * b)
    se <- sqrt(drop(crossprod(contrast, vcov(fit) %*% contrast)))
    data.frame(delta = delta, delta.se = se, delta.t.stat = delta / se,
               tier = tier_label, mu = sum(shares * b[hidden]),
               n = nrow(data), num.groups = length(unique(data$employer)))
}

# The primary comparison gives each eligible opening equal weight within shown/hidden.
pooled_estimates <- function(data, outcome) {
    data$y <- as.numeric(data[[outcome]])
    data <- data[is.finite(data$y), ]
    overall <- felm(y ~ shown | 0 | 0 | employer, data = data)
    by_tier <- felm(y ~ 0 + tier + tier:shown | 0 | 0 | employer, data = data)
    tiers <- levels(data$tier)
    slopes <- paste0("tier", tiers, ":shown")
    delta <- c(coef(overall)[["shown"]], coef(by_tier)[slopes])
    se <- sqrt(c(vcov(overall)["shown", "shown"], diag(vcov(by_tier))[slopes]))
    hidden <- subset(data, shown == 0)
    data.frame(delta = unname(delta), delta.se = unname(se), delta.t.stat = unname(delta / se),
               tier = c("Pooled", tiers),
               mu = c(mean(hidden$y), as.numeric(tapply(hidden$y, hidden$tier, mean))),
               n = c(nrow(data), as.integer(table(data$tier))),
               num.groups = c(length(unique(data$employer)),
                              as.integer(tapply(data$employer, data$tier, n_distinct))))
}

get_outcomes <- function(data, standardized = FALSE) {
    estimates <- lapply(to.estimate, function(params) {
        eligible <- subset(data, eval(parse(text = params$restrictions)))
        if (standardized) {
            overall <- arm_average(eligible, params$outcome, "Pooled")
            by_tier <- lapply(split(eligible, eligible$tier), function(x)
                arm_average(x, params$outcome, as.character(x$tier[1])))
            result <- bind_rows(overall, bind_rows(by_tier))
        } else {
            result <- pooled_estimates(eligible, params$outcome)
        }
        transform(result, outcome = params$label)
    })
    result <- bind_rows(estimates)
    result$outcome <- factor(result$outcome, levels = vapply(to.estimate, function(x) x$label, character(1)))
    result
}

first <- filter(df.all, is.first.opening)
samples <- list("All cells, all openings" = df.all, "All cells, first" = first,
                "Ambiguous, first" = filter(first, G4 | G5 | G6),
                "Explicit, first" = filter(first, G2 | G3))
files <- c("trt_effects", "trt_effects_all_first", "trt_effects_ambiguous", "trt_effects_explicit")
results <- list()
for (i in seq_along(samples)) {
    estimates <- get_outcomes(samples[[i]])
    saveRDS(estimates, file.path("../computed_objects", paste0(files[i], ".rds")))
    results[[i]] <- transform(estimates, sample = names(samples)[i])
}

disclosure <- filter(df.all, G2 | G3 | G4 | G5 | G6) %>%
    mutate(arm = ifelse(G2 | G3, "Explicit", "Ambiguous"))
sensitivity <- get_outcomes(disclosure, standardized = TRUE)
results[[length(results) + 1]] <- transform(sensitivity, sample = "Two arms, standardized")
saveRDS(bind_rows(results), "../computed_objects/trt_effects_robust.rds")
