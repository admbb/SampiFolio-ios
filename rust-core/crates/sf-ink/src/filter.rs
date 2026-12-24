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
        // Tuned for Apple Pencil 240Hz coalesced sampling: lower phase lag, crisp corners.
        Self::new(12.0, 0.15, 1.5)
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
}
