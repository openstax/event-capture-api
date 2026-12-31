# frozen_string_literal: true

class Api::V0::StatementsController < Api::V0::BaseController
  # The S3 sink files each statement by its timestamp. One it can't parse stops the sink for every later statement.
  TIMESTAMP_FORMAT = /\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}/

  def create

#    render json: params.to_json, status: 201
    # Try as single statement, first
    statement, error = bind_statement(params[:statement])
    if error
      # If that errors, complaining about unrequested keys "_json" try as array
      if error.messages[0].include? '_json'
        statements = params[:_json]
        statements.each do |statement|
          statement, error = bind_statement(statement)
          render(json: error, status: error.status_code) and return if error
          post_xapi_kafka data: statement
        end
      else
        # Some other error
        render(json: error, status: error.status_code) and return
      end
    else
      # no error, one statement
      post_xapi_kafka data: statement
    end
    render nothing: true, status: 201

  end

  def bind_statement(data)
    statement, error = bind(data, Api::V0::Bindings::Statement)
    return [statement, error] if error || parseable_timestamp?(statement.timestamp)

    [statement, binding_error(status_code: 422, messages: ['timestamp must be an ISO 8601 date and time'])]
  end

  def parseable_timestamp?(timestamp)
    timestamp.match?(TIMESTAMP_FORMAT) && DateTime.iso8601(timestamp).present?
  rescue Date::Error
    false
  end

  def post_xapi_kafka(data:)

    avro_kafka_data = KafkaAvroTurf.instance.encode(data.to_hash,
                                                    schema_name: 'org.adlnet.xapi.Statement',
                                                    validate: true)

    KafkaClient.async_produce(data: avro_kafka_data, topic: 'xapi_statement')

  end
end
