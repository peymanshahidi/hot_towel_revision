# Extract only the treatment, outcomes, and listing-time covariates for the Python fit.
suppressPackageStartupMessages(library(data.table))
args <- commandArgs(trailingOnly = TRUE)
applications <- as.data.table(readRDS(args[1]))
eligible <- applications[tier == "High Tier" & hr_charge_rate > .01 &
                         prior_earnings > .01 & prior_hours > .01]
stopifnot(all(eligible$is.first.opening == TRUE), all(eligible$ambigious.arm == TRUE))

outcomes <- eligible[, .(earnings = mean(log(prior_earnings)), hours = mean(log(prior_hours))),
                     by = .(economic_opening, employer, contractor.shown)]
fields <- c("economic_opening", "level1", "level2", "opening_title", "first_skill", "second_skill",
            "duration_weeks", "odesk_hours_pref", "job_desc_length", "has_attachment",
            "employer_country", "prior_spend", "prior_economic_openings", "prior_contractors",
            "employer_signup_date", "allocated_ts")
listings <- unique(eligible[, ..fields])
stopifnot(!anyDuplicated(outcomes$economic_opening), !anyDuplicated(outcomes$employer),
          !anyDuplicated(listings$economic_opening))
listings[, tenure_days := as.numeric(difftime(allocated_ts, employer_signup_date, units = "days"))]
listings[, month := format(allocated_ts, "%Y-%m")]
openings <- merge(outcomes, listings, by = "economic_opening", sort = TRUE)
stopifnot(!anyNA(openings$contractor.shown))
openings[, shown := as.integer(contractor.shown == TRUE)]
openings[, c("employer", "contractor.shown", "economic_opening", "allocated_ts",
             "employer_signup_date") := NULL]
fwrite(openings, args[2])
