# frozen_string_literal: true

require 'rails_helper'

include SchemaRegistryHelpers

RSpec.describe Api::V0::EventsController, type: :request do
  before { use_fake_schema_registry }

  describe 'OPTIONS /events' do
    it 'returns allowed origin for openstax.org' do
      process :options, api_v0_events_path, headers: {
        'Access-Control-Request-Method': 'POST',
        'Origin': 'https://openstax.org'
      }

      expect(response.headers).to include 'Access-Control-Allow-Origin'
      expect(response.headers['Access-Control-Allow-Origin']).to eq 'https://openstax.org'
    end

    it 'does not allow unknown origins' do
      process :options, api_v0_events_path, headers: {
        'Access-Control-Request-Method': 'POST',
        'Origin': 'https://randomsite.com'
      }

      expect(response.headers).not_to include 'Access-Control-Allow-Origin'
    end

    it 'does not allow sneaky bad guys' do
      process :options, api_v0_events_path, headers: {
        'Access-Control-Request-Method': 'POST',
        'Origin': 'https://notopenstax.org'
      }

      expect(response.headers).not_to include 'Access-Control-Allow-Origin'
    end

    it 'allows heroku (dev)' do
      process :options, api_v0_events_path, headers: {
        'Access-Control-Request-Method': 'POST',
        'Origin': 'https://rex-web.herokuapp.com'
      }

      expect(response.headers).to include 'Access-Control-Allow-Origin'
      expect(response.headers['Access-Control-Allow-Origin']).to eq 'https://rex-web.herokuapp.com'
    end

    it 'allows heroku (prod)' do
      process :options, api_v0_events_path, headers: {
        'Access-Control-Request-Method': 'POST',
        'Origin': 'https://rex-web-production.herokuapp.com'
      }

      expect(response.headers).to include 'Access-Control-Allow-Origin'
      expect(response.headers['Access-Control-Allow-Origin']).to eq 'https://rex-web-production.herokuapp.com'
    end

    it 'allows heroku (pr)' do
      process :options, api_v0_events_path, headers: {
        'Access-Control-Request-Method': 'POST',
        'Origin': 'https://rex-web-foobar-as-3-s-3.herokuapp.com'
      }

      expect(response.headers).to include 'Access-Control-Allow-Origin'
      expect(response.headers['Access-Control-Allow-Origin']).to eq 'https://rex-web-foobar-as-3-s-3.herokuapp.com'
    end

    it 'allows subdomains (sandbox)' do
      process :options, api_v0_events_path, headers: {
        'Access-Control-Request-Method': 'POST',
        'Origin': 'https://release-foo.sandbox.openstax.org'
      }

      expect(response.headers).to include 'Access-Control-Allow-Origin'
      expect(response.headers['Access-Control-Allow-Origin']).to eq 'https://release-foo.sandbox.openstax.org'
    end
  end

  describe 'POST /events' do
    let(:user_id) { '123' }
    let(:data1) {
      {
        "app": "tutor",
        "target": "study_guides",
        "context": "bookuuid",
        "flavor": "full-screen-v2",
        "medium": "in-app",
        "client_clock_occurred_at": "2020-10-06T18:14:22Z",
        "client_clock_sent_at": "2020-10-06T18:14:22Z",
        'type': 'org.openstax.ec.nudged_v1',
        'version': '1',
        'source_uri': 'https://rex.example.com/some/book/id?book_id=34343',
        'session_uuid': 'ed3cdd93-6688-4fcb-b5b3-da3e71052454',
        'session_order': 42
      }
    }

    let(:data2) {
      {
        "app": "foobar",
        "target": "foo target",
        "context": "foo uuid",
        "flavor": "full-screen-v2",
        "medium": "in-app",
        "client_clock_occurred_at": "2020-10-06T18:14:22Z",
        "client_clock_sent_at": "2020-10-06T18:14:22Z",
        'type': 'org.openstax.ec.nudged_v1',
        'session_uuid': 'ed3cdd93-6688-4fcb-b5b3-da3e71052454',
        'session_order': 42,
        'version': '1',
        'source_uri': 'https://rex.example.com/some/exercise?id=34343',
        'source_metadata': {
          'content_id': "3ff3f27f-9bd2-42b3-b517-72bca70ead26",
          'scope_id': "9f488967-ec5f-41bf-b6e1-e8560c3c0f44",
        }
      }
    }

    let(:attributes) do
      {
        'events': [
          {
            'data': data1,
          },
          {
            'data': data2,
          }
        ]
      }
    end

    let(:attributes_short) do
      {
        'events': [
          {
            'data': data1,
          }
        ]
      }
    end

    let(:agent) { 'agent' }
    let(:ip_address) { '1.1.1.1' }

    let(:avro_turf) { KafkaAvroTurf.instance }

    before do
      allow(TopicsConfig).to receive(:get_topic_for_event).and_return('foo_topic')
    end

    it 'successfully calls the API and sends a data message to kafka' do
      expect(KafkaClient).to receive(:async_produce).twice
      expect(avro_turf).to receive(:encode).twice
        .with(hash_excluding( user_agent: agent, ip_address: ip_address), anything)

      post api_v0_events_path, params: attributes

      expect(response).to have_http_status(201)
    end

    it 'reports an event the schema rejects and still sends the rest of the batch' do
      allow(avro_turf).to receive(:encode) do |data, **|
        raise Avro::SchemaValidator::ValidationError if data[:app] == 'tutor'

        'encoded'
      end
      expect(Raven).to receive(:capture_exception)
        .with(kind_of(Avro::SchemaValidator::ValidationError), extra: { event_type: 'org.openstax.ec.nudged_v1' })
      expect(KafkaClient).to receive(:async_produce).once.with(data: 'encoded', topic: 'foo_topic')

      post api_v0_events_path, params: attributes

      expect(response).to have_http_status(201)
    end

    it 'does not swallow other errors' do
      allow(avro_turf).to receive(:encode).and_return('encoded')
      allow(KafkaClient).to receive(:async_produce).and_raise(Kafka::Error)

      expect { post api_v0_events_path, params: attributes }.to raise_error(Kafka::Error)
    end

    context 'with interacted_element events encoded against the real schema' do
      let(:interacted) do
        {
          'type': 'org.openstax.ec.interacted_element_v1',
          'session_uuid': 'ed3cdd93-6688-4fcb-b5b3-da3e71052454',
          'session_order': 3,
          'source_uri': 'https://openstax.org/books/physics/pages/1-introduction',
          'client_clock_occurred_at': '2020-10-06T18:14:22Z',
          'client_clock_sent_at': '2020-10-06T18:14:22Z',
          'target_id': 'next',
          'target_type': 'button',
          'target_attributes': { 'listIndex': 2 },
          'context_id': 'toc',
          'context_type': 'region',
          'context_attributes': {}
        }
      end

      it 'sends one with a number in target_attributes' do
        expect(KafkaClient).to receive(:async_produce).once.with(data: kind_of(String), topic: 'foo_topic')

        post api_v0_events_path, params: { events: [{ data: interacted }] }, as: :json

        expect(response).to have_http_status(201)
      end

      it 'reports one whose query string is not UTF-8 and still sends the rest of the batch' do
        not_utf8 = interacted.merge('source_uri': 'https://openstax.org/books/physics/pages/1-introduction?q=a%A0b')
        expect(Raven).to receive(:capture_exception)
          .with(kind_of(EncodingError), extra: { event_type: 'org.openstax.ec.interacted_element_v1' })
        expect(KafkaClient).to receive(:async_produce).once.with(data: kind_of(String), topic: 'foo_topic')

        post api_v0_events_path, params: { events: [{ data: not_utf8 }, { data: interacted }] }, as: :json

        expect(response).to have_http_status(201)
      end
    end

    it 'gives a 422 with error messages for any invalid event and sends none to Kafka' do
      expect(KafkaClient).not_to receive(:async_produce)

      data1.delete(:session_uuid)
      post api_v0_events_path, params: attributes

      expect(response).to have_http_status(422)
      expect(JSON.parse(response.body)["messages"]).to include(
        /Event \[0\]: invalid value for "session_uuid/
      )
    end

    context 'when the request is a started_session' do
      let(:data) do
        {
          'type': 'org.openstax.ec.started_session_v1',
          'session_uuid': 'ed3cdd93-6688-4fcb-b5b3-da3e71052454',
          'source_uri': 'https://rex.example.com/login',
          'referrer': 'https://google.com',
          'client_clock_occurred_at': '2020-10-06T18:14:22Z',
          'client_clock_sent_at': '2020-10-06T18:14:22Z',
        }
      end
      let(:event_attributes) do
        {
          'events': [ { 'data': data } ]
        }
      end
      let(:headers) {
        {
          'User-Agent' => agent
        }
      }

      before do
        allow_any_instance_of(ActionDispatch::Request).
          to receive(:remote_ip).
            and_return(ip_address)

        allow(KafkaClient).to receive(:async_produce)
      end

      it 'sets the ip address and user agent' do
        expect(avro_turf).to receive(:encode).
          with(hash_including( user_agent: agent, ip_address: ip_address), anything)

        post api_v0_events_path, params: event_attributes, headers: headers
      end

      it 'sends occurred_at to kafka' do
        expect(avro_turf).to receive(:encode).with(hash_including(occurred_at: kind_of(Integer)), anything)
        post api_v0_events_path, params: event_attributes, headers: headers
      end

      it 'does not send the other timestamps to kafka' do
        expect(avro_turf).to receive(:encode).with(hash_not_including(
          client_clock_sent_at: anything, client_clock_occurred_at: anything
        ), anything)
        post api_v0_events_path, params: event_attributes, headers: headers
      end
    end

    context 'when a logged-in user submits an event' do
      let(:user_id) { 'd8388680-80cf-4fdb-95bb-829a46342115' }
      let(:user_data) { { 'user_uuid': user_id } }

      before { stub_current_user_uuid(user_id) }

      it 'is sent to kafka with a user_id' do
        expect(KafkaClient).to receive(:async_produce)

        post api_v0_events_path, params: attributes_short

        expect(response).to have_http_status(201)
      end
    end

    context 'submits an event without a logged in user' do
      it 'is sent to kafka w/out a user id' do
        expect(KafkaClient).to receive(:async_produce)

        post api_v0_events_path, params: attributes_short

        expect(response).to have_http_status(201)
      end
    end
  end
end
