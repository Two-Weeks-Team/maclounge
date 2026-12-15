use pyo3::{exceptions::PyValueError, prelude::*};
fn fail(e: impl ToString) -> PyErr {
    PyValueError::new_err(e.to_string())
}
#[pyclass]
struct Database(std::sync::Mutex<cottage_core::Core>);
#[pymethods]
impl Database {
    #[new]
    fn new(path: &str) -> PyResult<Self> {
        Ok(Self(std::sync::Mutex::new(
            cottage_core::Core::open(path.as_ref()).map_err(fail)?,
        )))
    }
    fn query(&self, py: Python<'_>, sql: &str, args: &str) -> PyResult<String> {
        let values = serde_json::from_str(args).map_err(fail)?;
        py.detach(|| {
            let rows = self
                .0
                .lock()
                .map_err(fail)?
                .query(sql, values)
                .map_err(fail)?;
            serde_json::to_string(&rows).map_err(fail)
        })
    }
    fn claim(&self, py: Python<'_>, at: &str) -> PyResult<String> {
        py.detach(|| {
            Ok(self
                .0
                .lock()
                .map_err(fail)?
                .claim_executable(at)
                .map_err(fail)?
                .to_string())
        })
    }
}
#[pyfunction]
fn scrub(s: &str) -> (String, Vec<String>) {
    cottage_core::scrub(s)
}
#[pymodule]
fn _core(m: &Bound<'_, PyModule>) -> PyResult<()> {
    m.add_class::<Database>()?;
    m.add_function(wrap_pyfunction!(scrub, m)?)?;
    Ok(())
}
