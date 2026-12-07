********************************************************************************
* CALLAWAY-SANT'ANNA ESTIMATION (PDSI BIN WEATHER CONTROLS)
* Uses 002 process_data outcomes without constructing or rescaling them.
* Tables: 2, 2B, 2C, 3, 4, 4B, 4C, 4D, 4E (Table 5 removed)
* Tables 2C, 4C and 4E use winsorized copies; original outcomes unchanged.
* Sample: unmatched eligible county-years; no propensity-score matching
* Models: never-treated (default) and not-yet-treated (method(ipw))
* Tables contain overall ATT from estat simple; PNG event studies from estat event.
* Common complete-case sample for Tables 2-4E; yield outcomes exempt.
* March PDSI bins and prior-five-year FULL-YEAR PDSI bin counts.
* Neutral (-1 to 1) PDSI bins are excluded as reference categories.
********************************************************************************
version 18.0
clear all
set more off

local gvar cs_did2
local preL -5
local postL 10

* Winsorization thresholds, applied on each outcome's regression scale.
global CS_WINSOR_LOW  5
global CS_WINSOR_HIGH 95
if ($CS_WINSOR_LOW <= 0 | $CS_WINSOR_HIGH >= 100 | ///
    $CS_WINSOR_LOW >= $CS_WINSOR_HIGH) {
    di as error "Winsorization percentiles must satisfy 0 < LOW < HIGH < 100."
    exit 198
}

global CS_ESTDIR "${estpath}dec6_2026/unmatched/CS"
global CS_FIGDIR "${figpath}dec6_2026/unmatched/CS"
cap mkdir "${estpath}dec6_2026"
cap mkdir "${estpath}dec6_2026/unmatched"
cap mkdir "$CS_ESTDIR"
cap mkdir "${figpath}dec6_2026"
cap mkdir "${figpath}dec6_2026/unmatched"
cap mkdir "$CS_FIGDIR"

* Remove any Table 5 exports left by older runs in the target directories.
foreach m in unmatched {
    foreach d in never notyet {
        capture erase "$CS_ESTDIR/CS_table5_`m'_`d'.tex"
    }
}

foreach package in csdid drdid {
    capture which `package'
    if _rc ssc install `package', replace
}

use "${datapath}nrd_data_cleaned", clear
keep if ogal_share >= 0.01
drop if allocation > 0 & allocation < 0.25

* Weather measures: lagged/previous-five-year precip, Tmax, and GDD,
* plus March PDSI indicators and prior-five-year annual PDSI bin counts.
* Both groups use the neutral (-1 to 1) PDSI category as reference.

local pdsi_march_controls ///
    pdsi_march_lt_neg3 pdsi_march_neg3_to_neg1 ///
    pdsi_march_pos1_to_3 pdsi_march_gt_3
local pdsi_prior5_controls ///
    pdsi_prev5_n_lt_neg3 pdsi_prev5_n_neg3_to_neg1 ///
    pdsi_prev5_n_pos1_to_3 pdsi_prev5_n_gt_3

* The new variables must have been merged into nrd_data_cleaned upstream.
foreach v in `pdsi_march_controls' `pdsi_prior5_controls' {
    capture confirm numeric variable `v'
    if _rc {
        di as error "Missing PDSI bin variable: `v'. Merge the revised 001_01B weather panel into nrd_data_cleaned."
        exit 111
    }
}


* Fail early rather than silently regenerating missing dependent variables.
local outcomes ///
    irr_corn_ln_ins_acres irr_corn_ln_yield irr_corn_cov_level ///
    irr_corn_ins_acres irr_corn_yield irr_corn_ln_liab irr_corn_liab ///
    irr_corn_mean_rp irr_corn_cpl irr_corn_ppl irr_corn_spl ///
    irr_corn_total_cost irr_corn_prem irr_corn_sub ///
    irr_corn_ln_total_cost irr_corn_ln_prem irr_corn_ln_sub ///
    irr_corn_cost_pia irr_corn_prem_pia irr_corn_sub_pia
foreach v of local outcomes {
    confirm numeric variable `v'
}
confirm numeric variable `gvar'

* Updated weather controls, matching 004_01B DiD (without DiD-only FE/trends).
* csdid handles its own group-time comparisons; no i.fips/i.year terms.
global controls_irr_corn_ac ///
    drill_mor irr_acres_mor ///
    precip_lag1 precip_5yr_avg maxtemp_lag1 maxtemp_5yr_avg ///
    `pdsi_march_controls' `pdsi_prior5_controls' gdd_lag1 gdd_5yr_avg ///
    sat_thick sat_thick_sq
global psm_gvar `gvar'
global psm_preL `preL'
global psm_postL `postL'

********************************************************************************
* Common complete-case estimation sample for Tables 2-4E only.
* Do not let either yield outcome restrict other outcomes' samples.
* No matching is performed before estimation.
********************************************************************************
local yield_outcomes irr_corn_ln_yield irr_corn_yield
local main_outcomes : list outcomes - yield_outcomes
local sample_regressors drill_mor irr_acres_mor ///
    precip_lag1 precip_5yr_avg maxtemp_lag1 maxtemp_5yr_avg ///
    `pdsi_march_controls' `pdsi_prior5_controls' gdd_lag1 gdd_5yr_avg ///
    sat_thick sat_thick_sq fips year `gvar'
egen byte __missing_main = rowmiss(`main_outcomes' `sample_regressors')
gen byte common_sample = (__missing_main == 0)
drop __missing_main
label var common_sample "Complete data for Tables 2-4E, excluding yields"
quietly count if common_sample
noi di as text "CS complete-case county-year observations before estimation: " ///
    as result %12.0fc r(N)

********************************************************************************
* Use the original eligible county-year panel; no matching or support trimming.
********************************************************************************
xtset fips year



********************************************************************************
* CS estimation + event-study exports + ATT collection
********************************************************************************
cap program drop cs_run_one
program define cs_run_one, rclass
    syntax , DV(name) TABLE(string) MATCHSLUG(string) MATCHLAB(string) DESIGN(string)

    local ny ""
    local comp "Never-treated controls"
    if "`design'" == "notyet" {
        local ny "notyet method(ipw)"
        local comp "Not-yet-treated controls (IPW)"
    }

    quietly csdid `dv' $controls_irr_corn_ac, ///
        ivar(fips) time(year) gvar($psm_gvar) `ny' vce(cluster fips)
    local N = e(N)
    * CS-DiD can exclude observations internally; verify the effective N.
    * This reference is reset separately for each comparison-group variant.
    local is_yield = inlist("`dv'", "irr_corn_ln_yield", "irr_corn_yield", "irr_corn_ln_yield_w")
    if !`is_yield' {
        if $CS_EXPECT_N < 0 {
            global CS_EXPECT_N = `N'
            noi di as result "Fixed CS sample: `matchslug', `design', N = " %12.0fc `N'
        }
        else if `N' != $CS_EXPECT_N {
            di as error "Non-yield CS sample mismatch: `matchslug', `design', Table `table', `dv'"
            di as error "Observed N = `N'; expected N = " $CS_EXPECT_N
            exit 459
        }
    }

    * ATT averaged over treated groups and post-treatment periods.
    quietly estat simple
    matrix CS_T = r(table)
    local att = el(CS_T,1,1)
    local se  = el(CS_T,2,1)
    local p   = el(CS_T,4,1)

    * Event-study graph including pre-treatment estimates.
    quietly estat event, window($psm_preL $psm_postL)
    csdid_plot, ///
        title("`dv'", size(medsmall)) ///
        subtitle("`matchlab' | `comp'", size(small)) ///
        xtitle("Years relative to first GQR") ///
        ytitle("ATT") ///
        yline(0, lpattern(dash)) ///
        name(csplot, replace)
    graph export "$CS_FIGDIR/CS_table`table'_`dv'_`matchslug'_`design'.png", ///
        as(png) replace width(1800)

    return scalar att = `att'
    return scalar se  = `se'
    return scalar p   = `p'
    return scalar N   = `N'
end

* Compute cutoffs within the unmatched complete-case input panel, excluding
* missing outcomes (including missing yields). Use identical cutoffs for
* both CS comparison-group variants; internal group-time samples may differ.
cap program drop cs_winsor
program define cs_winsor
    syntax , DV(name)
    quietly _pctile `dv' if !missing(`dv'), p($CS_WINSOR_LOW $CS_WINSOR_HIGH)
    local lo = r(r1)
    local hi = r(r2)
    gen double `dv'_w = min(max(`dv', `lo'), `hi') if !missing(`dv')
    label var `dv'_w "Winsorized `dv'"
end

* For the unmatched sample produce nine tables for both control-group variants.
cap program drop cs_run_tables
program define cs_run_tables
    syntax , MATCHSLUG(string) MATCHLAB(string)

    foreach outcome in irr_corn_ln_ins_acres irr_corn_ln_yield irr_corn_cov_level ///
        irr_corn_ln_liab irr_corn_total_cost irr_corn_prem irr_corn_sub ///
        irr_corn_ln_total_cost irr_corn_ln_prem irr_corn_ln_sub {
        cs_winsor, dv(`outcome')
    }

    foreach design in never notyet {
        global CS_EXPECT_N = -1
        foreach table in 2 2B 2C 3 4 4B 4C 4D 4E {
            local dvs ""
            if "`table'" == "2"  local dvs "irr_corn_ln_ins_acres irr_corn_ln_yield irr_corn_cov_level irr_corn_ln_liab"
            if "`table'" == "2B" local dvs "irr_corn_ins_acres irr_corn_yield irr_corn_cov_level irr_corn_liab"
            if "`table'" == "2C" local dvs "irr_corn_ln_ins_acres_w irr_corn_ln_yield_w irr_corn_cov_level_w irr_corn_ln_liab_w"
            if "`table'" == "3"  local dvs "irr_corn_mean_rp irr_corn_cpl irr_corn_ppl irr_corn_spl"
            if "`table'" == "4"  local dvs "irr_corn_total_cost irr_corn_prem irr_corn_sub"
            if "`table'" == "4B" local dvs "irr_corn_ln_total_cost irr_corn_ln_prem irr_corn_ln_sub"
            if "`table'" == "4C" local dvs "irr_corn_total_cost_w irr_corn_prem_w irr_corn_sub_w"
            if "`table'" == "4D" local dvs "irr_corn_cost_pia irr_corn_prem_pia irr_corn_sub_pia"
            if "`table'" == "4E" local dvs "irr_corn_ln_total_cost_w irr_corn_ln_prem_w irr_corn_ln_sub_w"

            local winsor = inlist("`table'", "2C", "4C", "4E")
            local winsor_caption ""
            if `winsor' local winsor_caption "; winsorized at $CS_WINSOR_LOW/$CS_WINSOR_HIGH percentiles"

            local k : word count `dvs'
            local tablefile "$CS_ESTDIR/CS_table`table'_`matchslug'_`design'.tex"
            tempname fh
            file open `fh' using "`tablefile'", write text replace
            file write `fh' "\begin{table}[!htbp]" _n "\centering" _n
            file write `fh' "\caption{Callaway--Sant'Anna: Table `table' (`matchlab'; `design'`winsor_caption')}" _n
            file write `fh' "\begin{tabular}{l*{`k'}{c}}" _n "\hline\hline" _n
            file write `fh' "Outcome"
            foreach dv of local dvs {
                file write `fh' " & \scriptsize\detokenize{`dv'}"
            }
            file write `fh' " \\" _n "\hline" _n
            local attrow "Overall ATT"
            local serow  "SE"
            local nrow   "Observations"
            foreach dv of local dvs {
                di as txt "CS `matchslug' `design' Table `table': `dv'"
                cs_run_one, dv(`dv') table(`table') matchslug(`matchslug') ///
                    matchlab("`matchlab'") design(`design')
                local a : display %9.3f r(att)
                local s : display %9.3f r(se)
                local n : display %9.0fc r(N)
                local a = strtrim("`a'")
                local s = strtrim("`s'")
                local n = strtrim("`n'")
                local stars ""
                if r(p) < .01      local stars "***"
                else if r(p) < .05 local stars "**"
                else if r(p) < .10 local stars "*"
                local attrow `"`attrow' & `a'`stars'"'
                local serow  `"`serow' & (`s')"'
                local nrow   `"`nrow' & `n'"'
            }
            file write `fh' `"`attrow' \\"' _n
            file write `fh' `"`serow' \\"' _n
            file write `fh' "\hline" _n
            file write `fh' `"`nrow' \\"' _n
            file write `fh' "\hline\hline" _n "\end{tabular}" _n
            file write `fh' "\begin{minipage}{0.95\linewidth}\footnotesize" _n
            file write `fh' "Notes: Overall ATT from estat simple; county-clustered standard errors. "
            file write `fh' "Treatment cohort: cs_did2. Sample: `matchlab'. "
            file write `fh' "Comparison group: `design'. "
            if `winsor' {
                file write `fh' "Outcomes capped at the $CS_WINSOR_LOW and $CS_WINSOR_HIGH percentiles of nonmissing outcomes in the unmatched complete-case input panel, on the regression scale. "
            }
            file write `fh' "Controls: drilling, irrigated acres, lagged precipitation, "
            file write `fh' "five-year precipitation, lagged maximum temperature, "
            file write `fh' "five-year maximum temperature, March PDSI bin indicators, "
            file write `fh' "prior-five-year annual PDSI bin counts (neutral bin omitted), "
            file write `fh' "lagged GDD, five-year GDD, "
            file write `fh' "saturated thickness, and its square. "
            file write `fh' "*** p<0.01, ** p<0.05, * p<0.10." _n
            file write `fh' "\end{minipage}" _n "\end{table}" _n
            file close `fh'
        }
    }
end

********************************************************************************
* Unmatched sample: all eligible county-years
********************************************************************************
keep if common_sample == 1
quietly count
noi di as text "Unmatched CS common-sample panel rows: " as result %12.0fc r(N)
cs_run_tables, matchslug(unmatched) matchlab("Unmatched")

di as result "CS tables saved to $CS_ESTDIR"
di as result "CS event-study PNGs saved to $CS_FIGDIR"
