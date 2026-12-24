# Watches the assistant itself.

# An alert on the queue that failed ten times is set aside. Someone must look.
# This rule only shows in the Azure portal: sending it to the assistant would
# use the pipeline that is in trouble.
resource "azurerm_monitor_metric_alert" "alerts_set_aside" {
  name                = "alerts-set-aside-${local.names[var.regions[0]]}"
  description         = "The workers could not process an alert after ten tries."
  resource_group_name = azurerm_resource_group.main[var.regions[0]].name
  scopes              = [module.alert_pipeline.queue.namespace_id]
  severity            = 1
  frequency           = "PT1M"
  window_size         = "PT5M"
  tags                = local.tags

  criteria {
    metric_namespace = "Microsoft.ServiceBus/namespaces"
    metric_name      = "DeadletteredMessages"
    aggregation      = "Maximum"
    operator         = "GreaterThan"
    threshold        = 0
  }
}

locals {
  worker_log = <<-KQL
    ContainerLogV2
    | where PodNamespace == "assistant" and ContainerName == "worker"
    | extend Entry = parse_json(tostring(LogMessage))
  KQL

  # Each chart: title, how to draw it, and the question it asks the logs.
  dashboard_charts = [
    {
      title = "Workers running"
      look  = "timechart"
      query = <<-KQL
        KubePodInventory
        | where Namespace == "assistant" and ControllerName startswith "worker-" and PodStatus == "Running"
        | summarize Workers = dcount(Name) by bin(TimeGenerated, 1m)
      KQL
    },
    {
      title = "Alerts processed each minute"
      look  = "timechart"
      query = <<-KQL
        ${local.worker_log}
        | where Entry.event == "alert_processed"
        | summarize Alerts = count() by bin(TimeGenerated, 1m), Outcome = tostring(Entry.outcome)
      KQL
    },
    {
      title = "Target: 95% of alerts diagnosed within 120 seconds"
      look  = "table"
      query = <<-KQL
        ${local.worker_log}
        | where Entry.event == "alert_processed" and Entry.outcome != "resolved"
        | summarize Seconds = min(todouble(Entry.seconds)) by tostring(Entry.incident)
        | summarize Alerts = count(), Median = percentile(Seconds, 50), P95 = percentile(Seconds, 95),
            WithinTarget = round(100.0 * countif(Seconds <= 120) / count(), 1)
      KQL
    },
    {
      title = "Causes found"
      look  = "piechart"
      query = <<-KQL
        ${local.worker_log}
        | where Entry.event == "incident_diagnosed"
        | summarize Incidents = count() by Cause = tostring(Entry.cause)
      KQL
    },
  ]
  dashboard_time = { durationMs = 3600000 } # The last hour.
}

# One page in the Azure portal with the health of the assistant.
resource "azurerm_application_insights_workbook" "assistant" {
  name                = uuidv5("url", "https://incident-assistant/${local.names[var.regions[0]]}")
  display_name        = "Incident assistant"
  location            = var.regions[0]
  resource_group_name = azurerm_resource_group.main[var.regions[0]].name
  source_id           = lower(azurerm_log_analytics_workspace.main[var.regions[0]].id)
  tags                = local.tags

  data_json = jsonencode({
    version = "Notebook/1.0"
    items = concat(
      [{
        type = 10
        name = "queue"
        content = {
          version      = "MetricsItem/2.0"
          title        = "Alerts waiting, and alerts set aside"
          size         = 0
          chartType    = 2
          metricScope  = 0
          resourceType = "microsoft.servicebus/namespaces"
          resourceIds  = [module.alert_pipeline.queue.namespace_id]
          timeContext  = local.dashboard_time
          metrics = [for metric in ["ActiveMessages", "DeadletteredMessages"] : {
            namespace   = "microsoft.servicebus/namespaces"
            metric      = "microsoft.servicebus/namespaces--${metric}"
            aggregation = 3 # The highest value.
          }]
        }
      }],
      [for index, chart in local.dashboard_charts : {
        type = 3
        name = "chart-${index}"
        content = {
          version                 = "KqlItem/1.0"
          title                   = chart.title
          query                   = chart.query
          visualization           = chart.look
          size                    = 0
          queryType               = 0
          resourceType            = "microsoft.operationalinsights/workspaces"
          crossComponentResources = [for workspace in azurerm_log_analytics_workspace.main : workspace.id]
          timeContext             = local.dashboard_time
        }
      }],
    )
  })
}
