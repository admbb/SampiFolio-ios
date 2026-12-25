//! 1-Euro low-latency adaptive jitter filter for Apple Pencil coordinates & pressure.

#[derive(Clone, Copy, Debug)]
struct LowPass {
    initialized: bool,
    y: f32,
}

impl LowPass {
    const fn new() -> Self {
        Self {
            initialized: false,
            y: 0.0,
        }
    }

    fn apply(&mut self, x: f32, alpha: f32) -> f32 {
        if !self.initialized {
            self.initialized = true;
            self.y = x;
        } else {
            self.y = alpha * x + (1.0 - alpha) * self.y;
        }
        self.y
    }

    fn reset(&mut self) {
        self.initialized = false;
        self.y = 0.0;
    }
}

#[derive(Clone, Copy, Debug)]
pub struct OneEuroFilter2D {
    min_cutoff: f32,
    beta: f32,
    d_cutoff: f32,
    last_time_s: f64,
    x_filt: LowPass,
    y_filt: LowPass,
    dx_filt: LowPass,
    dy_filt: LowPass,
    prev_x: f32,
    prev_y: f32,
    initialized: bool,
}

impl OneEuroFilter2D {
    pub const fn new(min_cutoff: f32, beta: f32, d_cutoff: f32) -> Self {
        Self {
            min_cutoff,
            beta,
            d_cutoff,
            last_time_s: 0.0,
            x_filt: LowPass::new(),
            y_filt: LowPass::new(),
            dx_filt: LowPass::new(),
            dy_filt: LowPass::new(),
            prev_x: 0.0,
            prev_y: 0.0,
            initialized: false,
        }
    }

    pub fn reset(&mut self) {
        self.initialized = false;
        self.x_filt.reset();
        self.y_filt.reset();
        self.dx_filt.reset();
        self.dy_filt.reset();
    }

    /// Hot-updates filter hyperparameters without resetting the running filter state.
    pub fn update_params(&mut self, min_cutoff: f32, beta: f32, d_cutoff: f32) {
        if min_cutoff.is_finite() {
            self.min_cutoff = min_cutoff.clamp(0.5, 60.0);
        }
        if beta.is_finite() {
            self.beta = beta.clamp(0.0, 2.0);
        }
        if d_cutoff.is_finite() {
            self.d_cutoff = d_cutoff.clamp(0.1, 20.0);
        }
    }

    #[inline]
    fn smoothing_factor(dt: f32, cutoff: f32) -> f32 {
        let r = core::f32::consts::TAU * cutoff * dt;
        r / (r + 1.0)
    }

    pub fn filter(&mut self, x: f32, y: f32, timestamp_ns: u64) -> (f32, f32) {
        if !x.is_finite() || !y.is_finite() {
            return if self.initialized {
                (self.prev_x, self.prev_y)
            } else {
                (0.0, 0.0)
            };
        }
        let t = (timestamp_ns as f64) * 1e-9;
        if !self.initialized {
            self.initialized = true;
            self.last_time_s = t;
            self.prev_x = x;
            self.prev_y = y;
            self.x_filt.apply(x, 1.0);
            self.y_filt.apply(y, 1.0);
            return (x, y);
        }
        let dt = ((t - self.last_time_s) as f32).clamp(1.0 / 480.0, 0.1);
        self.last_time_s = t;

        let dx = (x - self.prev_x) / dt;
        let dy = (y - self.prev_y) / dt;
        self.prev_x = x;
        self.prev_y = y;

        let a_d = Self::smoothing_factor(dt, self.d_cutoff);
        let edx = self.dx_filt.apply(dx, a_d);
        let edy = self.dy_filt.apply(dy, a_d);
        let speed = edx.hypot(edy);

        let cutoff = self.min_cutoff + self.beta * speed;
        let a = Self::smoothing_factor(dt, cutoff);
        (self.x_filt.apply(x, a), self.y_filt.apply(y, a))
    }
}

impl Default for OneEuroFilter2D {
    fn default() -> Self {
        // 120Hz/240Hz Apple Pencil low-lag tuning:
        // Higher min_cutoff cuts slow-writing stickiness; higher beta speeds up sharp turns.
        Self::new(18.0, 0.35, 1.5)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn non_finite_inputs_do_not_poison_filter_state() {
        let mut f = OneEuroFilter2D::default();
        assert_eq!(f.filter(f32::NAN, 10.0, 0), (0.0, 0.0));
        assert_eq!(f.filter(f32::INFINITY, 10.0, 1_000_000), (0.0, 0.0));

        let (x0, y0) = f.filter(100.0, 200.0, 10_000_000);
        assert_eq!((x0, y0), (100.0, 200.0));

        let (xn, yn) = f.filter(f32::NAN, 10.0, 18_000_000);
        assert!(xn.is_finite() && yn.is_finite());
        assert_eq!((xn, yn), (100.0, 200.0));

        let (x1, y1) = f.filter(105.0, 205.0, 26_000_000);
        assert!(x1.is_finite() && y1.is_finite());
    }

    #[test]
    fn default_tuning_has_lower_lag_than_previous_default() {
        let mut fast = OneEuroFilter2D::default();
        let mut old = OneEuroFilter2D::new(12.0, 0.15, 1.5);
        let dt_ns = 4_166_667_u64; // ~240Hz

        // Seed both at origin
        fast.filter(0.0, 0.0, 0);
        old.filter(0.0, 0.0, 0);

        // Step response: new default should track closer to target 100.0
        let mut fast_step_err = 0.0_f32;
        let mut old_step_err = 0.0_f32;
        for i in 1..=6 {
            let t = i as u64 * dt_ns;
            let (fx, _) = fast.filter(100.0, 0.0, t);
            let (ox, _) = old.filter(100.0, 0.0, t);
            fast_step_err += (100.0 - fx).abs();
            old_step_err += (100.0 - ox).abs();
        }
        assert!(
            fast_step_err < old_step_err,
            "expected lower step lag ({fast_step_err} < {old_step_err})"
        );

        // Slow ramp response
        let mut fast_ramp = OneEuroFilter2D::default();
        let mut old_ramp = OneEuroFilter2D::new(12.0, 0.15, 1.5);
        let mut fast_ramp_err = 0.0_f32;
        let mut old_ramp_err = 0.0_f32;
        for i in 0..=20 {
            let t = i as u64 * dt_ns;
            let target = i as f32 * 0.8;
            let (fx, _) = fast_ramp.filter(target, 0.0, t);
            let (ox, _) = old_ramp.filter(target, 0.0, t);
            fast_ramp_err += (target - fx).abs();
            old_ramp_err += (target - ox).abs();
        }
        assert!(
            fast_ramp_err < old_ramp_err,
            "expected lower slow-ramp lag ({fast_ramp_err} < {old_ramp_err})"
        );
    }
}
