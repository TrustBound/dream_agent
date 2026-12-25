import dream_agent/runtime.{
  type IdleDriver, type Runtime, type WaitingWorker, run_idle_worker,
}

pub fn wait_for_work(
  runtime: Runtime(services),
  worker: WaitingWorker,
  committed: session,
  driver: IdleDriver(session),
) -> Nil {
  run_idle_worker(runtime, worker, committed, driver)
}
