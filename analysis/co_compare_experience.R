#!/usr/bin/env Rscript

suppressPackageStartupMessages(library(data.table))
source("opening_experience.R")

applications <- as.data.table(readRDS("../etl/transformed/small_applications.rds"))
eligible <- applications[hr_charge_rate > 0.01 & prior_earnings > 0.01 & prior_hours > 0.01]
saveRDS(opening_experience(eligible, "Applicant"), "../computed_objects/compare_experience.rds")
