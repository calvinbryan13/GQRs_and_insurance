********************************************************************************
* GPS-matched county-year DiD regressions -- DECEMBER 2026
* Tables 2, 2B, 2C, 3, 4, 4B, 4C, 4D, 4E
*
* Difference from the previous binary PSM version:
*   Generalized propensity score (GPS) for a SEMICONTINUOUS treatment: allocation.
*   County-level treatment dose = mean POSITIVE allocation in exposed years;
*   unexposed counties have dose 0. Never treat zero doses as normal data.
*
*   (1) Logit: Pr(county ever receives a positive allocation | baseline X)
*   (2) OLS among exposed counties: ln(positive dose) | baseline X
*       with homoskedastic Gaussian residual on the log-dose scale.
*   (3) For each treated county i at its dose t_i>0, calculate the
*       positive-dose GPS: r(t_i,X_j) = Pr(exposed|X_j) *
*       phi[(ln(t_i)-mu_j)/sigma] / (sigma*t_i)
*       for the treated county AND each unexposed potential control.
*   (4) Match each treated county to one never-exposed county without
*       replacement, on standardized differences in ln GPS at dose t_i
*       AND log-odds of exposure. Require common support in exposure PS.
*       Greedy matching order: descending probability of exposure.
*
* Three designs: (A) prior insurance, (B) aquifer thickness, (C) both.
* The matching unit is COUNTY, and the post-matching regression unit is
* COUNTY-YEAR. The continuous contemporaneous 'allocation' regressor remains
* in each DiD/FE specification: coefficients retain their original units.
*
* Tables 2-4E use the same complete-case sample for non-yield outcomes.
* Yield is exempt, because its missingness is substantial.
* Diagnostic county crosswalks and covariate balance CSVs are exported.
*
* GPS identification requires adequate exposure overlap and conditional
* ignorability for the proposed design; clustered FE regression alone does
* not establish this. SEs do not include the uncertainty from GPS fitting
* and matching. For formal causal inference use an appropriate bootstrap
* clustered by county that re-estimates both steps.
*
* References: Hirano & Imbens (2004); two-part GPS for semicontinuous dose:
* https://pmc.ncbi.nlm.nih.gov/articles/PMC10583890/
********************************************************************************
version 18.0
clear all
set more off

* Winsorization cutoffs for Tables 2C, 4C and 4E (as in previous script).
global GPS_WINSOR_LOW  5
global GPS_WINSOR_HIGH 95
if ($GPS_WINSOR_LOW <= 0 | $GPS_WINSOR_HIGH >= 100 | ///
    $GPS_WINSOR_LOW >= $GPS_WINSOR_HIGH) {
    di as error "Winsorization percentiles must satisfy 0 < LOW < HIGH < 100."
    exit 198
}

* Preserve the existing dated directory structure, but use GPS_matching.
global GPS_OUTDIR "${estpath}dec6_2026/GPS_matching"
cap mkdir "${estpath}dec6_2026"
cap mkdir "$GPS_OUTDIR"

* This version does NOT use psmatch2; matching is performed in native Mata.
foreach package in reghdfe ftools estout avar {
    capture which `package'
    if _rc ssc install `package', replace
}

********************************************************************************
* 1. Load pre-processed county-year data -- DO NOT construct outcomes here
********************************************************************************
use "${datapath}nrd_data_cleaned", clear
keep if ogal_share >= 0.01


* Fail early if a required processed outcome is absent. Missing outcomes must
* be produced in the processing script, not re-created in the regression script.
local outcome_vars ///
    irr_corn_ln_ins_acres irr_corn_ln_yield irr_corn_cov_level ///
    irr_corn_ins_acres irr_corn_yield irr_corn_ln_liab irr_corn_liab ///
    irr_corn_mean_rp irr_corn_cpl irr_corn_ppl irr_corn_spl ///
    irr_corn_total_cost irr_corn_prem irr_corn_sub ///
    irr_corn_ln_total_cost irr_corn_ln_prem irr_corn_ln_sub ///
    irr_corn_cost_pia irr_corn_prem_pia irr_corn_sub_pia

foreach v of local outcome_vars {
    confirm numeric variable `v'
}

********************************************************************************
* 2. Controls from original county-year setup
********************************************************************************
* PDSI bins from 001_01B_extract_weather_cropland_prior5_pdsi_bins.R.
* March bins are five mutually exclusive indicators; omit -1 to 1 as baseline.
* Historical bins count the preceding five FULL-YEAR PDSI values (not March).
* Their five counts sum to 5 for complete histories, so omit -1 to 1 as
* the reference category to avoid perfect collinearity with the intercept.
* The omitted middle-bin variables remain in the underlying dataset.
local pdsi_march_controls ///
    pdsi_march_lt_neg3 pdsi_march_neg3_to_neg1 ///
    pdsi_march_pos1_to_3 pdsi_march_gt_3
local pdsi_prior5_controls ///
    pdsi_prev5_n_lt_neg3 pdsi_prev5_n_neg3_to_neg1 ///
    pdsi_prev5_n_pos1_to_3 pdsi_prev5_n_gt_3

* Give an explicit error if the revised weather panel has not yet been merged
* into nrd_data_cleaned by the upstream data-processing do-file.
foreach v in `pdsi_march_controls' `pdsi_prior5_controls' {
    capture confirm numeric variable `v'
    if _rc {
        display as error "Missing PDSI bin variable: `v'. Merge the revised 001_01B weather panel into nrd_data_cleaned before running this do-file."
        exit 111
    }
}

local weather_controls precip_lag1 precip_5yr_avg maxtemp_lag1 maxtemp_5yr_avg ///
    `pdsi_march_controls' `pdsi_prior5_controls' gdd_lag1 gdd_5yr_avg
local controls_irr_corn_ac allocation drill_mor irr_acres_mor `weather_controls' sat_thick sat_thick_sq i.state_fips##year
local controls_irr_corn_no_st allocation drill_mor irr_acres_mor `weather_controls' i.state_fips##year

global controls_irr_corn_ac `controls_irr_corn_ac'
global controls_irr_corn_no_st `controls_irr_corn_no_st'

********************************************************************************
* 2A. Define common complete-case sample for Tables 2-4E only
*
* Table 5 outcomes are deliberately NOT in outcome_vars or the restriction.
* Yield outcomes are excluded from sample selection, so their N can be lower.
* Apply the common restriction to the final outcome regressions. Counties must
* have at least 2 complete-case years to enter GPS matching (avoid FE singletons).
********************************************************************************
local yield_outcomes irr_corn_ln_yield irr_corn_yield
local main_outcomes : list outcome_vars - yield_outcomes
local common_regressors allocation drill_mor irr_acres_mor `weather_controls' ///
    sat_thick sat_thick_sq fips state_fips year

egen byte main_sample_missing = rowmiss(`main_outcomes' `common_regressors')
gen byte common_sample = (main_sample_missing == 0)
label var common_sample "Complete data for Tables 2-4E, excluding yields"
drop main_sample_missing

quietly count if common_sample == 1
display as text "Tables 2-4E complete-case rows (before matching): " ///
    as result %12.0fc r(N)

********************************************************************************
* 3. County-level baseline covariates and positive-allocation treatment dose
********************************************************************************
xtset fips year

count if allocation < 0 & !missing(allocation)
if r(N) {
    di as error "Negative allocation values found. Two-part GPS requires allocation >= 0."
    exit 459
}

bys fips: egen first_treat = min(cond(allocation > 0 & !missing(allocation), year, .))
gen byte ever_treated = !missing(first_treat)
label var ever_treated "County ever receives a positive allocation"

gen byte untreated_for_match = (year < first_treat) if ever_treated == 1
replace untreated_for_match = 1 if ever_treated == 0
label var untreated_for_match "Pre-exposure observations for matching covariates"

* The common sample will be used AFTER county-level matching, but each county
* is made eligible only if it has >=2 complete rows for the main regressions.
bys fips: egen n_common_years = total(common_sample)

tempfile panel_master county_base rpcoef stcoef doses county_matchvars ///
    county_match_rp county_match_st county_match_both
save `panel_master', replace

preserve
    keep if untreated_for_match == 1
    keep fips state_fips ogal_share ever_treated year irr_corn_mean_rp sat_thick
    collapse (mean) rp_pre_mean=irr_corn_mean_rp st_pre_mean=sat_thick ///
        ogal_share state_fips (count) n_pre=year, by(fips ever_treated)
    save `county_base', replace
restore

preserve
    keep if untreated_for_match == 1
    keep fips year irr_corn_mean_rp
    drop if missing(irr_corn_mean_rp)
    statsby rp_pre_slope=_b[year], by(fips) clear: regress irr_corn_mean_rp year
    save `rpcoef', replace
restore

preserve
    keep if untreated_for_match == 1
    keep fips year sat_thick
    drop if missing(sat_thick)
    statsby st_pre_slope=_b[year], by(fips) clear: regress sat_thick year
    save `stcoef', replace
restore

* Mean allocation among the POSITIVE allocation years, not across years in
* which allocation equals zero. The positive dose is on the original scale.
preserve
    keep if allocation > 0 & !missing(allocation)
    collapse (mean) county_dose=allocation (count) n_pos_alloc_years=year, by(fips)
    save `doses', replace
restore

use `county_base', clear
merge 1:1 fips using `rpcoef', nogen
merge 1:1 fips using `stcoef', nogen
merge 1:1 fips using `doses', nogen
replace county_dose = 0 if ever_treated == 0
replace n_pos_alloc_years = 0 if ever_treated == 0

* Mark counties that can enter the main common-sample county-year panel.
preserve
    use `panel_master', clear
    keep fips n_common_years
    bysort fips: keep if _n == 1
    tempfile eligibility
    save `eligibility', replace
restore
merge 1:1 fips using `eligibility', keep(match) nogen
keep if n_common_years >= 2

drop if missing(ever_treated, rp_pre_mean, rp_pre_slope, ///
    st_pre_mean, st_pre_slope, ogal_share, county_dose)
assert county_dose > 0 if ever_treated == 1
assert county_dose == 0 if ever_treated == 0

* Standardize baseline covariates on the pool eligible for GPS matching.
* If a covariate is constant, set its z-score to 0 (logit/OLS will omit it).
foreach v in rp_pre_mean rp_pre_slope st_pre_mean st_pre_slope ogal_share {
    quietly summarize `v'
    if missing(r(sd)) | r(sd) <= 0 {
        gen double z_`v' = 0
    }
    else {
        gen double z_`v' = (`v' - r(mean))/r(sd)
    }
}

isid fips
save `county_matchvars', replace

********************************************************************************
* 3A. Mata: 1:1 two-part GPS matching against never-exposed controls
*
* Compare POSITIVE-dose density scores evaluated at EACH exposed county's
* dose (not observed GPS scores at different doses). Additionally match on
* the exposure propensity logit, to honor the point mass at allocation=0.
* The pair's two observations receive the same reference treatment dose.
********************************************************************************
mata:
void gps_hurdle_nn()
{
    real matrix d
    real colvector exposed, ps, mu, dose, county, logitps
    real colvector tr, co, ranked, available, free, selected, partner, mdist
    real colvector lc, diffs, gdiffs, pdiffs, bestidx
    real scalar sigma, sdgps, sdlogit, minc, maxc
    real scalar k, i, j, m, targetlog, best, chosen, n

    d       = st_data(., "ever_treated gps_p gps_mu county_dose fips gps_logit")
    n       = rows(d)
    exposed = d[,1]
    ps      = d[,2]
    mu      = d[,3]
    dose    = d[,4]
    county  = d[,5]
    logitps = d[,6]

    tr      = selectindex(exposed :== 1)
    co      = selectindex(exposed :== 0)
    sigma   = st_numscalar("GPS_POS_SIGMA")
    sdgps   = st_numscalar("GPS_SD_LOGR")
    sdlogit = st_numscalar("GPS_SD_LOGIT")
    minc    = min(ps[co])
    maxc    = max(ps[co])

    // Harder-to-match exposed counties (higher propensity) are matched first.
    ranked = tr[order(-ps[tr], 1)]
    free = J(rows(co), 1, 1)
    selected = J(n, 1, 0)
    partner  = J(n, 1, .)
    mdist    = J(n, 1, .)

    for (k=1; k<=rows(ranked); k++) {
        i = ranked[k]
        if (ps[i] < minc | ps[i] > maxc) continue
        available = selectindex(free :== 1)
        if (rows(available)==0) break
        j = co[available]

        targetlog = ln(ps[i])-ln(sigma)-ln(dose[i])-.5*ln(2*pi())-.5*((ln(dose[i])-mu[i])/sigma)^2

        lc = ln(ps[j]):-ln(sigma):-ln(dose[i]):-.5*ln(2*pi()):-.5*((ln(dose[i]):-mu[j]):/sigma):^2

        gdiffs = abs(lc :- targetlog) :/ sdgps
        pdiffs = abs(logitps[j] :- logitps[i]) :/ sdlogit
        diffs = sqrt(gdiffs:^2 :+ pdiffs:^2)
        bestidx = selectindex(diffs :== min(diffs))
        best = bestidx[1]
        chosen = j[best]

        free[available[best]] = 0
        selected[i] = 1
        selected[chosen] = 1
        partner[i] = county[chosen]
        partner[chosen] = county[i]
        mdist[i] = diffs[best]
        mdist[chosen] = diffs[best]
    }
    st_store(., "gps_matched", selected)
    st_store(., "gps_partner_fips", partner)
    st_store(., "gps_distance", mdist)
}
end

********************************************************************************
* 3B. Fit two-part GPS, match, and export paired-county diagnostics
********************************************************************************
cap program drop gps_build_sample
program define gps_build_sample
    syntax , COVARS(string) MASTER(string) MATCHFILE(string) SLUG(string)

    use "`master'", clear
    quietly count if ever_treated == 1
    if r(N) < 8 {
        di as error "`slug': too few positive-dose counties for the GPS model."
        exit 2001
    }
    quietly count if ever_treated == 0
    if r(N) == 0 {
        di as error "`slug': no unexposed controls for GPS matching."
        exit 2000
    }

    quietly logit ever_treated `covars'
    predict double gps_p, pr
    replace gps_p = max(1e-8, min(1 - 1e-8, gps_p))
    gen double gps_logit = ln(gps_p / (1 - gps_p))

    gen double ln_county_dose = ln(county_dose) if ever_treated == 1
    quietly regress ln_county_dose `covars' if ever_treated == 1
    scalar GPS_POS_SIGMA = e(rmse)
    if missing(GPS_POS_SIGMA) | GPS_POS_SIGMA <= 1e-10 {
        di as error "`slug': log-positive allocation has no estimable residual variance."
        di as error "A continuous log-normal GPS is unsuitable for this dose distribution."
        exit 459
    }
    predict double gps_mu, xb
    assert !missing(gps_p, gps_mu)

    * Overall GPS at the OBSERVED dose is a point mass for zero allocation
    * and a conditional density for positive allocation. Do not compare
    * these different types of scores directly when matching.
    gen double gps_logr_obs = ln(1 - gps_p) if ever_treated == 0
    replace gps_logr_obs = ln(gps_p) - ln(GPS_POS_SIGMA) ///
        - ln(county_dose) - .5*ln(2 * 3.141592653589793) ///
        - .5*((ln(county_dose) - gps_mu)/GPS_POS_SIGMA)^2 ///
        if ever_treated == 1

    quietly summarize gps_logr_obs if ever_treated == 1
    scalar GPS_SD_LOGR = cond(r(sd) > 0 & !missing(r(sd)), r(sd), 1)
    quietly summarize gps_logit
    scalar GPS_SD_LOGIT = cond(r(sd) > 0 & !missing(r(sd)), r(sd), 1)

    gen byte gps_matched = 0
    gen double gps_partner_fips = .
    gen double gps_distance = .
    mata: gps_hurdle_nn()

    quietly count if ever_treated == 1 & gps_matched == 1
    local npairs = r(N)
    if `npairs' == 0 {
        di as error "`slug': no treated-control pairs within propensity overlap."
        exit 459
    }
    quietly count if ever_treated == 0 & gps_matched == 1
    assert r(N) == `npairs'
    display as text "`slug': GPS-matched treated-control COUNTY pairs = " ///
        as result %9.0fc `npairs'

    * Give controls the treatment dose of their matched exposed partner.
    tempfile pair_doses
    preserve
        keep if gps_matched == 1 & ever_treated == 1
        keep gps_partner_fips county_dose
        rename gps_partner_fips fips
        rename county_dose gps_pair_refdose
        isid fips
        save `pair_doses', replace
    restore
    merge 1:1 fips using `pair_doses', keep(master match) nogen
    replace gps_pair_refdose = county_dose if gps_matched == 1 & ever_treated == 1
    gen double gps_logr_at_pairdose = ln(gps_p) - ln(GPS_POS_SIGMA) ///
        - ln(gps_pair_refdose) - .5*ln(2 * 3.141592653589793) ///
        - .5*((ln(gps_pair_refdose) - gps_mu)/GPS_POS_SIGMA)^2 ///
        if gps_matched == 1
    assert !missing(gps_logr_at_pairdose) if gps_matched == 1

    * Export a county crosswalk with matching scores and baseline covariates.
    preserve
        keep if gps_matched == 1
        keep fips ever_treated county_dose gps_pair_refdose gps_p gps_mu ///
            gps_logit gps_logr_obs gps_logr_at_pairdose gps_partner_fips ///
            gps_distance `covars'
        sort ever_treated fips
        export delimited using "$GPS_OUTDIR/GPS_pairs_`slug'.csv", replace
        save "$GPS_OUTDIR/GPS_pairs_`slug'.dta", replace
    restore

    * Compute baseline standardized mean differences (SMD) before/after.
    tempname posth
    tempfile smdfile
    postfile `posth' str55 covariate double smd_before double smd_after ///
        using `smdfile', replace
    foreach v of local covars {
        quietly summarize `v' if ever_treated == 1
        local mean_t0 = r(mean)
        local sd_t0 = r(sd)
        quietly summarize `v' if ever_treated == 0
        local mean_c0 = r(mean)
        local sd_c0 = r(sd)
        local denom0 = sqrt((`sd_t0'^2 + `sd_c0'^2)/2)
        local diff0 = cond(`denom0' > 0 & !missing(`denom0'), ///
            (`mean_t0' - `mean_c0')/`denom0', 0)

        quietly summarize `v' if ever_treated == 1 & gps_matched == 1
        local mean_t1 = r(mean)
        local sd_t1 = r(sd)
        quietly summarize `v' if ever_treated == 0 & gps_matched == 1
        local mean_c1 = r(mean)
        local sd_c1 = r(sd)
        local denom1 = sqrt((`sd_t1'^2 + `sd_c1'^2)/2)
        local diff1 = cond(`denom1' > 0 & !missing(`denom1'), ///
            (`mean_t1' - `mean_c1')/`denom1', 0)
        post `posth' ("`v'") (`diff0') (`diff1')
    }
    postclose `posth'
    preserve
        use `smdfile', clear
        export delimited using "$GPS_OUTDIR/GPS_balance_`slug'.csv", replace
        quietly summarize smd_after
        display as text "`slug': baseline SMD report exported."
    restore

    preserve
        keep if gps_matched == 1
        keep fips
        isid fips
        save "`matchfile'", replace
    restore
end

* A: pre-policy insurance levels/trends and Ogallala exposure
gps_build_sample, covars("z_rp_pre_mean z_rp_pre_slope z_ogal_share") ///
    master("`county_matchvars'") matchfile("`county_match_rp'") slug(gps_preinsurance)

* B: pre-policy groundwater levels/trends and Ogallala exposure
gps_build_sample, covars("z_st_pre_mean z_st_pre_slope z_ogal_share") ///
    master("`county_matchvars'") matchfile("`county_match_st'") slug(gps_groundwater)

* C: joint covariates
gps_build_sample, covars("z_rp_pre_mean z_rp_pre_slope z_st_pre_mean z_st_pre_slope z_ogal_share") ///
    master("`county_matchvars'") matchfile("`county_match_both'") slug(gps_both)

********************************************************************************
* 4. Helper programs
********************************************************************************
cap program drop gps_reg3
program define gps_reg3
    syntax , DV(string) PREFIX(string)

    * Every non-yield regression must retain exactly the pre-established
    * post-matching sample. Yield models are allowed to have a smaller N.
    local is_yield = inlist("`dv'", "irr_corn_ln_yield", "irr_corn_yield", "irr_corn_ln_yield_w")

    eststo `prefix'1: reghdfe `dv' $controls_irr_corn_ac, vce(cluster fips) absorb(fips)
    if !`is_yield' {
        if e(N) != $GPS_EXPECT_N {
            di as error "Sample mismatch: `dv' spec 1; N=" e(N) ///
                "; expected " $GPS_EXPECT_N
            exit 459
        }
        quietly count if !e(sample)
        if r(N) != 0 {
            di as error "Sample mismatch: `dv' spec 1 excludes " r(N) " panel rows"
            exit 459
        }
    }

    eststo `prefix'2: reghdfe `dv' allocation i.state_fips##year, vce(cluster fips) absorb(fips)
    if !`is_yield' {
        if e(N) != $GPS_EXPECT_N {
            di as error "Sample mismatch: `dv' spec 2; N=" e(N) ///
                "; expected " $GPS_EXPECT_N
            exit 459
        }
        quietly count if !e(sample)
        if r(N) != 0 {
            di as error "Sample mismatch: `dv' spec 2 excludes " r(N) " panel rows"
            exit 459
        }
    }

    eststo `prefix'3: reghdfe `dv' $controls_irr_corn_no_st, vce(cluster fips) absorb(fips)
    if !`is_yield' {
        if e(N) != $GPS_EXPECT_N {
            di as error "Sample mismatch: `dv' spec 3; N=" e(N) ///
                "; expected " $GPS_EXPECT_N
            exit 459
        }
        quietly count if !e(sample)
        if r(N) != 0 {
            di as error "Sample mismatch: `dv' spec 3 excludes " r(N) " panel rows"
            exit 459
        }
    }
end

* Winsorize on the actual full-control estimation sample for each outcome.
* For non-yield outcomes this is the fixed common sample; for yield, exclude
* missing outcomes and any additional singleton rows. Keep missing values missing.
cap program drop gps_winsor
program define gps_winsor
    syntax , DV(name)
    tempvar eligible
    quietly reghdfe `dv' $controls_irr_corn_ac, vce(cluster fips) absorb(fips)
    quietly gen byte `eligible' = e(sample)
    quietly _pctile `dv' if `eligible', p($GPS_WINSOR_LOW $GPS_WINSOR_HIGH)
    local winsor_lo = r(r1)
    local winsor_hi = r(r2)
    gen double `dv'_w = min(max(`dv', `winsor_lo'), `winsor_hi') if !missing(`dv')
    label var `dv'_w "Winsorized `dv'"
end

cap program drop export_gps_table
program define export_gps_table
    syntax anything(name=mods) , USING(string) TITLE(string) MATCHLAB(string) MTITLES(string)

    esttab `mods' using "`using'", ///
        replace ///
        title("`title'") ///
        mtitle(`mtitles') ///
        eqlabels(none) ///
        collabels(none) ///
        star(* 0.10 ** 0.05 *** 0.01) ///
        compress nogaps booktabs label alignment(D{.}{.}{-1}) ///
        cells(b(fmt(3) star) se(fmt(3) par)) ///
        stats(N r2, fmt(%9.0fc 3) labels(`"Observations"' `"R-Squared"')) ///
        addnotes("Standard errors clustered at the county level in parentheses." ///
                 "Includes county fixed effects and state-specific linear trends." ///
                 "Matching: `matchlab'.") ///
        substitute({table} {sidewaystable})
end

cap program drop run_gps_tables
program define run_gps_tables
    syntax , MATCHSLUG(string) MATCHLAB(string)

    * Lock down the effective sample for this matching design, including
    * reghdfe's singleton exclusion. The main common flag alone does not
    * necessarily guarantee the same effective e(sample) in every regression.
    quietly reghdfe irr_corn_ln_ins_acres $controls_irr_corn_ac, ///
        vce(cluster fips) absorb(fips)
    gen byte __common_esample = e(sample)
    keep if __common_esample == 1
    drop __common_esample
    quietly count
    global GPS_EXPECT_N = r(N)
    display as text "`matchslug': fixed non-yield sample N = " ///
        as result %12.0fc $GPS_EXPECT_N

    * TABLE 2: Agricultural outcomes: logged acreage, yield and liability, coverage in levels
    eststo clear
    gps_reg3, dv(irr_corn_ln_ins_acres) prefix(a)
    gps_reg3, dv(irr_corn_ln_yield) prefix(b)
    gps_reg3, dv(irr_corn_cov_level) prefix(c)
    gps_reg3, dv(irr_corn_ln_liab) prefix(d)
    export_gps_table ///
        a1 b1 c1 d1, ///
        using("$GPS_OUTDIR/GPS_table2_`matchslug'.tex") ///
        title("GPS-matched DiD: Agricultural outcomes: logged acreage, yield and liability, coverage in levels") ///
        matchlab("`matchlab'") ///
        mtitles(`"Ln(Insured acres)"' `"Ln(Yield)"' `"Coverage level"' `"Ln(Liability)"')

    * TABLE 2B: Agricultural outcomes: all levels
    eststo clear
    gps_reg3, dv(irr_corn_ins_acres) prefix(a)
    gps_reg3, dv(irr_corn_yield) prefix(b)
    gps_reg3, dv(irr_corn_cov_level) prefix(c)
    gps_reg3, dv(irr_corn_liab) prefix(d)
    export_gps_table ///
        a1 b1 c1 d1, ///
        using("$GPS_OUTDIR/GPS_table2B_`matchslug'.tex") ///
        title("GPS-matched DiD: Agricultural outcomes: all levels") ///
        matchlab("`matchlab'") ///
        mtitles(`"Insured acres"' `"Yield"' `"Coverage level"' `"Liability"')


    * TABLE 2C: Winsorized alternative to Table 2 (on the regression scale).
    foreach outcome in irr_corn_ln_ins_acres irr_corn_ln_yield irr_corn_cov_level irr_corn_ln_liab {
        gps_winsor, dv(`outcome')
    }
    eststo clear
    gps_reg3, dv(irr_corn_ln_ins_acres_w) prefix(a)
    gps_reg3, dv(irr_corn_ln_yield_w) prefix(b)
    gps_reg3, dv(irr_corn_cov_level_w) prefix(c)
    gps_reg3, dv(irr_corn_ln_liab_w) prefix(d)
    export_gps_table ///
        a1 b1 c1 d1, ///
        using("$GPS_OUTDIR/GPS_table2C_`matchslug'.tex") ///
        title("GPS-matched DiD: Winsorized agricultural outcomes (logged acreage, yield and liability; coverage in levels); $GPS_WINSOR_LOW/$GPS_WINSOR_HIGH percentiles") ///
        matchlab("`matchlab'") ///
        mtitles(`"Ln(Insured acres)"' `"Ln(Yield)"' `"Coverage level"' `"Ln(Liability)"')

    * TABLE 3: Insurance rates and liability-adjusted costs
    eststo clear
    gps_reg3, dv(irr_corn_mean_rp) prefix(a)
    gps_reg3, dv(irr_corn_cpl) prefix(b)
    gps_reg3, dv(irr_corn_ppl) prefix(c)
    gps_reg3, dv(irr_corn_spl) prefix(d)
    export_gps_table ///
        a1 b1 c1 d1, ///
        using("$GPS_OUTDIR/GPS_table3_`matchslug'.tex") ///
        title("GPS-matched DiD: Insurance rates and liability-adjusted costs") ///
        matchlab("`matchlab'") ///
        mtitles(`"Unsubsidized rate"' `"Total cost per liability"' `"Premium per liability"' `"Subsidy per liability"')

    * TABLE 4: Total insurance expenditures (dollars)
    eststo clear
    gps_reg3, dv(irr_corn_total_cost) prefix(a)
    gps_reg3, dv(irr_corn_prem) prefix(b)
    gps_reg3, dv(irr_corn_sub) prefix(c)
    export_gps_table ///
        a1 b1 c1, ///
        using("$GPS_OUTDIR/GPS_table4_`matchslug'.tex") ///
        title("GPS-matched DiD: Total insurance expenditures (dollars)") ///
        matchlab("`matchlab'") ///
        mtitles(`"Total policy cost"' `"Producer premium"' `"Government subsidy"')

    * TABLE 4B: Logged total insurance expenditures
    eststo clear
    gps_reg3, dv(irr_corn_ln_total_cost) prefix(a)
    gps_reg3, dv(irr_corn_ln_prem) prefix(b)
    gps_reg3, dv(irr_corn_ln_sub) prefix(c)
    export_gps_table ///
        a1 b1 c1, ///
        using("$GPS_OUTDIR/GPS_table4B_`matchslug'.tex") ///
        title("GPS-matched DiD: Logged total insurance expenditures") ///
        matchlab("`matchlab'") ///
        mtitles(`"Ln(Total policy cost)"' `"Ln(Producer premium)"' `"Ln(Government subsidy)"')

    * TABLE 4C: Alternative Table 4, with dependent variables winsorized.
    * Calculate cutoffs within the fixed post-matching estimation sample for
    * each matching design. Cap (do not drop) values beyond the two percentiles.
    * Original dollar outcomes and all other tables are left unchanged.
    foreach outcome in irr_corn_total_cost irr_corn_prem irr_corn_sub {
        gps_winsor, dv(`outcome')
    }

    eststo clear
    gps_reg3, dv(irr_corn_total_cost_w) prefix(a)
    gps_reg3, dv(irr_corn_prem_w) prefix(b)
    gps_reg3, dv(irr_corn_sub_w) prefix(c)
    export_gps_table ///
        a1 b1 c1, ///
        using("$GPS_OUTDIR/GPS_table4C_`matchslug'.tex") ///
        title("GPS-matched DiD: Total expenditures winsorized at $GPS_WINSOR_LOW/$GPS_WINSOR_HIGH percentiles (dollars)") ///
        matchlab("`matchlab'") ///
        mtitles(`"Winsorized total policy cost"' `"Winsorized producer premium"' `"Winsorized government subsidy"')

    * TABLE 4D: Insurance expenditures per insured acre (previously Table 4C)
    eststo clear
    gps_reg3, dv(irr_corn_cost_pia) prefix(a)
    gps_reg3, dv(irr_corn_prem_pia) prefix(b)
    gps_reg3, dv(irr_corn_sub_pia) prefix(c)
    export_gps_table ///
        a1 b1 c1, ///
        using("$GPS_OUTDIR/GPS_table4D_`matchslug'.tex") ///
        title("GPS-matched DiD: Insurance expenditures per insured acre (dollars per acre)") ///
        matchlab("`matchlab'") ///
        mtitles(`"Total cost per insured acre"' `"Premium per insured acre"' `"Subsidy per insured acre"')

    * TABLE 4E: Winsorized alternative to Table 4B (on the regression scale).
    foreach outcome in irr_corn_ln_total_cost irr_corn_ln_prem irr_corn_ln_sub {
        gps_winsor, dv(`outcome')
    }
    eststo clear
    gps_reg3, dv(irr_corn_ln_total_cost_w) prefix(a)
    gps_reg3, dv(irr_corn_ln_prem_w) prefix(b)
    gps_reg3, dv(irr_corn_ln_sub_w) prefix(c)
    export_gps_table ///
        a1 b1 c1, ///
        using("$GPS_OUTDIR/GPS_table4E_`matchslug'.tex") ///
        title("GPS-matched DiD: Winsorized logged total insurance expenditures; $GPS_WINSOR_LOW/$GPS_WINSOR_HIGH percentiles") ///
        matchlab("`matchlab'") ///
        mtitles(`"Ln(Total policy cost)"' `"Ln(Producer premium)"' `"Ln(Government subsidy)"')



end

********************************************************************************
* 5. Estimate the original county-year DiD specifications in the GPS samples
********************************************************************************
use `panel_master', clear
merge m:1 fips using `county_match_rp', keep(3) nogen
keep if common_sample == 1
run_gps_tables, matchslug(gps_preinsurance) ///
    matchlab("Two-part continuous GPS; pre-treatment insurance covariates")

use `panel_master', clear
merge m:1 fips using `county_match_st', keep(3) nogen
keep if common_sample == 1
run_gps_tables, matchslug(gps_groundwater) ///
    matchlab("Two-part continuous GPS; groundwater covariates")

use `panel_master', clear
merge m:1 fips using `county_match_both', keep(3) nogen
keep if common_sample == 1
run_gps_tables, matchslug(gps_both) ///
    matchlab("Two-part continuous GPS; insurance and groundwater covariates")

********************************************************************************
* End of file
********************************************************************************
